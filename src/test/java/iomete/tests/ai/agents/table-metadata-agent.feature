@lock=sql
Feature: AI kit table-metadata agent - suggests descriptions for a table in the data catalog

  The agent reads the table through the MCP server's `describe_table`, asks the model behind its
  Model Gateway alias, and returns a description for the table and each column; it saves nothing.
  The scenarios run it on the data catalog's indexed table, as the suite's admin, in both answers
  the kit gives (JSON, the event stream) and through the MCP tool that wraps it. No sample rows,
  so no compute is needed.

  Background:
    * if (!platformAtLeast('4.2.0')) { karate.log('platform ' + platformVersion + ' predates the agents API\'s camelCase names (runId, toolCalls), skipping'); karate.abort() }
    * url baseUrl
    * def aiKit = karate.callSingle('classpath:iomete/helpers/settings/ai-kit.feature', { baseUrl: baseUrl })
    * if (!aiKit.enabled) { karate.log('the AI kit is not deployed on this target, skipping'); karate.abort() }
    * read('classpath:iomete/helpers/settings/fail-unless-ai-kit.js')(aiKit)
    * if (!mcpServerEnabled) { karate.log('MCP is off on this environment, and the agent reads the table through it, skipping'); karate.abort() }

    * def agentId = 'table-metadata'
    * def kitAgents = karate.call('classpath:iomete/helpers/settings/ai-kit-agents.feature', { baseUrl: baseUrl })
    * if (kitAgents.status != 200 || !kitAgents.agents) karate.fail('agents/v1 answered ' + kitAgents.status + ' to the suite\'s admin, expected 200 with a list')
    * def agent = kitAgents.agents.find(a => a && a.id == agentId)
    * if (!agent) { karate.log('the AI kit on this target registers no ' + agentId + ' agent, skipping'); karate.abort() }
    * if (!agent.enabled && agent.reasonCode == 'model_unavailable') { karate.log('the ' + agentId + ' agent has no model behind its Model Gateway alias on this target, skipping'); karate.abort() }
    * if (!agent.enabled) karate.fail('the ' + agentId + ' agent is disabled: ' + JSON.stringify(agent))

    Given path 'api/v2/domains/' + domain + '/data-catalog/enabled'
    When method get
    * if (responseStatus == 501) { karate.log('data catalog is not enabled on this environment, skipping'); karate.abort() }
    Then status 204
    * def indexed = karate.callSingle('classpath:iomete/tests/catalog/setup/indexed-table.feature', { domain: domain })
    * def params = { catalog: '#(indexed.catalogName)', namespace: '#(indexed.database)', table: '#(indexed.tableName)' }

    * def isText = function(s){ return typeof s == 'string' && s.trim().length > 0 }
    * def columnNames = ['id', 'label']
    * def column = { name: '#string', description: '#? isText(_)' }
    * def kitOutput = { tableDescription: '#? isText(_)', notDescribed: '#array', schemaTruncated: false, samplesUnavailable: null, tableDescriptionWithheld: false }
    * def namesOf = function(list){ return list.map(c => c.name) }
    # a run waits on the model with nothing on the connection; the kit cuts it at 300 s, the MCP server at 330 s
    * configure readTimeout = 340000
    # another run's catalog sync briefly marks this run's tables deleted, so a not-found table is retried for about a minute
    * configure retry = { count: 12, interval: 5000 }

  Scenario: a run answered as JSON returns a description for the table and each column

    Given path 'agents/v1', agentId, 'runs'
    And header Accept = 'application/json'
    And request { domain: '#(domain)', params: '#(params)' }
    And retry until !(responseStatus == 404 && response.errorCode == 'TABLE_NOT_FOUND')
    When method post
    Then status 200
    And match response.runId == '#uuid'
    And match response.output contains kitOutput
    And match each response.output.columns contains column
    And match namesOf(response.output.columns).concat(namesOf(response.output.notDescribed)) contains only columnNames

  Scenario: a run answered as an event stream reports each step and ends with the same output
    Once the stream has begun the status is already 200, so a failed run shows only as its last
    event, `run.failed`.

    * def eventMessages = read('classpath:iomete/helpers/mcp/event-stream-messages.js')
    * def lastEvent = function(stream){ var events = eventMessages(stream); return events.length ? events[events.length - 1] : null }
    * def tableNotFound = function(stream){ var last = lastEvent(stream); return !!(last && last.error && last.error.errorCode == 'TABLE_NOT_FOUND') }
    Given path 'agents/v1', agentId, 'runs'
    And header Accept = 'text/event-stream'
    And request { domain: '#(domain)', params: '#(params)' }
    And retry until responseStatus != 200 || !tableNotFound(karate.toString(response))
    When method post
    Then status 200
    And match karate.response.header('content-type') contains 'text/event-stream'
    * def events = eventMessages(karate.toString(response))
    * match events[0] contains { runId: '#uuid' }
    * def last = events[events.length - 1]
    * if (last.error) karate.fail('the run failed: ' + redact(JSON.stringify(last.error)))
    * match events contains deep { tool: 'describe_table' }
    * match last.toolCalls == events.filter(e => e.tool).length
    * match last.output contains kitOutput
    * match each last.output.columns contains column
    * match namesOf(last.output.columns).concat(namesOf(last.output.notDescribed)) contains only columnNames

  Scenario: the MCP tool suggest_table_descriptions runs the agent and returns its suggestions
    The MCP server lists the tool only while the kit offers the agent to the caller, so a run
    where the server leaves it out skips.

    * def toolsList = call read('classpath:iomete/helpers/mcp/call-tool.feature') { method: 'tools/list' }
    * def toolName = 'suggest_table_descriptions'
    * if (!toolsList.result.tools.some(t => t.name == toolName)) { karate.log('the MCP server does not list ' + toolName + ', skipping'); karate.abort() }

    * def args = { domain: '#(domain)', catalog: '#(params.catalog)', namespace: '#(params.namespace)', table: '#(params.table)' }
    * def suggest = function(){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: toolName, args: args, allowToolError: true }) }
    # an error result carries its JSON in the text block only
    * def errorCode = function(r){ if (!r.result.isError) return null; try { return JSON.parse(r.result.content[0].text).code } catch (e) { return null } }
    * def suggestWithRetry = function(){ var r = suggest(); for (var i = 0; i < 12 && errorCode(r) == 'error.not_found'; i++) { java.lang.Thread.sleep(5000); r = suggest() } return r }
    * def suggested = suggestWithRetry()
    * if (suggested.result.isError) karate.fail(toolName + ' returned an error: ' + redact(suggested.result.content[0].text))
    * match suggested.result._meta['io.iomete/run_id'] == '#uuid'
    * def toolOutput = { table_description: '#? isText(_)', not_described: '#array', schema_truncated: false, samples_unavailable: null, table_description_withheld: false }
    * match suggested.structuredContent contains toolOutput
    * match each suggested.structuredContent.columns contains column
    * match namesOf(suggested.structuredContent.columns).concat(namesOf(suggested.structuredContent.not_described)) contains only columnNames
    * match suggested.structuredContent.resolved_domain.id == domain
