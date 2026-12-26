@lock=sql
Feature: MCP server - the tool contract customers' agents are written against

  Agents call MCP tools by name, with the arguments they were built for, and on-prem installs
  upgrade a few releases at a time. A renamed tool or a newly required argument breaks those
  agents on upgrade, and a platform change under a tool breaks what it answers. This checks
  the deployed server through the gateway, as the suite's admin:
  - tools/list stays backward compatible with setup/data/tools-baseline.json, the way an
    OpenAPI compatibility check guards a REST API (rules in helpers/mcp/breaking-changes.js),
    and with each tool in setup/data/tools-baseline-ai-kit.json whose agent the AI kit offers,
    or every one of them when the kit gives no usable answer, as the server lists them.
    It lives here, not in the server's tests, so a server change cannot update its own
    baseline in the same pull request.
  - a query runs through run_query and pages through get_query_result, so the platform side
    (iom-sql v1 and a live compute) still answers in the shape the tools promise.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.0.0')) { karate.log('MCP ships from 4.0.0, skipping on ' + platformVersion); karate.abort() }
    # MCP is off by default for customers
    * if (!mcpServerEnabled) { karate.log('MCP is off on this environment, skipping'); karate.abort() }
    # the flag turns on the server and its /mcp route together, so a wrong answer here is a fault
    Given url mcpBaseUrl
    And path 'mcp', 'version'
    When method get
    Then status 200
    And match response.service == 'iom-mcp-server'
    * url baseUrl

  Scenario: tools/list stays backward compatible with the baseline
    * def toolsListResponse = call read('classpath:iomete/helpers/mcp/call-tool.feature') { method: 'tools/list' }
    # the diff reads one page, so a paged list fails here instead of as removed tools
    * match toolsListResponse.result.nextCursor == '#notpresent'
    * def compare = read('classpath:iomete/helpers/mcp/breaking-changes.js')
    # the server lists the AI kit's tools only where the chart deploys the kit, which tells it so from 4.2.0;
    # the kit probe reads baseUrl, so it says nothing about a server IOMETE_MCP_URL points at
    * def separateServer = !read('classpath:iomete/helpers/mcp/same-endpoint.js')(mcpBaseUrl, baseUrl)
    * if (separateServer) karate.log('MCP calls go to ' + mcpBaseUrl + ', not ' + baseUrl + ', so the AI kit tools are not compared')
    * def aiKit = !separateServer && platformAtLeast('4.2.0') ? karate.callSingle('classpath:iomete/helpers/settings/ai-kit.feature', { baseUrl: baseUrl }) : null
    * read('classpath:iomete/helpers/settings/fail-unless-ai-kit.js')(aiKit)
    * def withAiKit = aiKit != null && aiKit.enabled
    # the server lists an agent's tool only while the kit offers that agent to the caller, and keeps it listed when the kit gives no usable answer
    * def kitAgents = withAiKit ? karate.call('classpath:iomete/helpers/settings/ai-kit-agents.feature', { baseUrl: baseUrl }) : null
    * if (kitAgents && kitAgents.status == 404) karate.fail('agents/v1 answered 404 although ai-kit/version answered as iom-ai-kit; the gateway routes both from one chart value')
    * def malformed = a => a == null || typeof a.id != 'string' || typeof a.enabled != 'boolean' || (!a.enabled && typeof a.reasonCode != 'string')
    * if (kitAgents && kitAgents.agents && kitAgents.agents.some(malformed)) karate.fail('agents/v1 answered an entry other than a string id, a boolean enabled and, when disabled, a string reasonCode: ' + JSON.stringify(kitAgents.agents))
    * def agentOfTool = { suggest_table_descriptions: 'table-metadata' }
    * def baseline = read('classpath:iomete/tests/mcp/setup/data/tools-baseline.json')
    * def aiKitBaseline = read('classpath:iomete/tests/mcp/setup/data/tools-baseline-ai-kit.json')
    * def unmapped = aiKitBaseline.filter(t => !agentOfTool[t.name]).map(t => t.name)
    * if (unmapped.length) karate.fail('no agent named in agentOfTool for: ' + unmapped.join(', '))
    * def expectedAiKitTools = !withAiKit ? [] : aiKitBaseline.filter(t => !kitAgents.answered || kitAgents.offered.indexOf(agentOfTool[t.name]) >= 0)
    * if (withAiKit) karate.log('the AI kit is deployed, comparing the tools of the agents it offers:', expectedAiKitTools.map(t => t.name).join(', ') || 'none')
    * def diff = compare(baseline.concat(expectedAiKitTools), toolsListResponse.result.tools)
    * karate.log('non-breaking tool changes:', diff.notes)
    * match diff.breaking == []

  Scenario: a query runs through run_query and pages through get_query_result
    * def sqlCompute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    # with sqlEditorV2 off MCP submits through the v1 SQL API, which only reaches a compute on the local plane;
    # with it on the query goes to v2, which has not been run on a remote plane for this scenario
    * if (isRemotePlane(sqlCompute.computeDataPlane)) { karate.log('compute is on a remote plane, skipping'); karate.abort() }
    * def data = karate.callSingle('classpath:iomete/tests/sql/setup/test-data.feature', { domain: domain })
    * def employees = data.employees
    * def callTool = function(name, args){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: args }) }
    * def typed = function(rows){ return rows.map(r => ({ id: Number(r.id), name: r.name, salary: Number(r.salary) })) }

    # the LIMIT is what makes all four rows pageable; without it only inline_row_limit + 1 are stored
    * def sql = 'SELECT * FROM ' + data.database + '.employees ORDER BY id LIMIT 10'
    # from 4.1.0 run_query submits where sqlEditorV2 points (read just before the submit), and the read finds the query there;
    # backend ships from 4.1.0, builds from main always have it
    * def submitBackend = platformAtLeast('4.1.0') ? read('classpath:iomete/helpers/mcp/submit-backend.js')(baseUrl) : '##string'
    * def runQueryRequest = { domain: '#(domain)', compute_cluster: '#(sqlCompute.computeName)', sql: '#(sql)', inline_row_limit: 2 }
    * def runQueryResponse = callTool('run_query', runQueryRequest)
    * match JSON.parse(runQueryResponse.result.content[0].text) == runQueryResponse.structuredContent
    * def query = runQueryResponse.structuredContent.value
    # run_query returns once its inline wait ends. On v2, which holds a new query before it runs, that can be before the
    # query completed: the inline rows are then not there to check, and the pages below carry the scenario. On v1 the
    # reply must be COMPLETED, as before
    * def inline = query.query_status == 'COMPLETED'
    * if (!inline && submitBackend != 'sql-v2') karate.fail('run_query answered ' + query.query_status + ' on v1, where this scenario expects the inline result of a completed query')
    * if (!inline) karate.log('run_query returned', query.query_status, 'before the query completed, so its inline rows are not checked')
    * match runQueryResponse.structuredContent contains deep { type: 'tool_result', links: '#array', meta: { trace_id: '#string', truncated: '#(inline)', risk: '#string' } }
    * match query contains { query_id: '#string', domain_source: 'argument', compute_cluster_source: 'argument' }
    # a failed query is a tool error, never a reply, so any other status here is a broken reply
    * match ['COMPLETED', 'PENDING', 'SUBMITTED', 'RUNNING'] contains query.query_status
    * match query.resolved_domain.id == domain
    * match query.resolved_compute_cluster.name == sqlCompute.computeName
    * def inlineResult = inline ? query.query_result : null
    * if (inline && !(inlineResult.truncated === true && inlineResult.returned_row_count == 2)) karate.fail('run_query inline result is not 2 rows marked truncated: ' + JSON.stringify(inlineResult))
    * def inlineRows = inline ? karate.match(typed(inlineResult.rows), employees.slice(0, 2)) : { pass: true }
    * if (!inlineRows.pass) karate.fail('run_query inline rows: ' + inlineRows.message)
    * def waitFinished = read('classpath:iomete/helpers/mcp/wait-query-finished.js')
    * def finalStatus = inline ? 'COMPLETED' : waitFinished(domain, query.query_id)
    * match finalStatus == 'COMPLETED'

    # cursor is sent only when there is one: the schema types it as a string, and null is not one
    * def getQueryResult = function(cursor){ const getQueryResultRequest = { domain: domain, query_id: query.query_id, limit: 2 }; if (cursor) getQueryResultRequest.cursor = cursor; return callTool('get_query_result', getQueryResultRequest) }
    * def firstPageResponse = getQueryResult(null)
    * def firstPage = firstPageResponse.structuredContent.value
    * def secondPageResponse = getQueryResult(firstPage.pagination.next_cursor)
    * def secondPage = secondPageResponse.structuredContent.value
    # on v1 every cell comes back as a string, whatever the column type; v2 keeps a number a number
    * def rowShape = submitBackend == 'sql-v2' ? { id: '#number', name: '#string', salary: '#number' } : { id: '#string', name: '#string', salary: '#string' }
    * match each firstPage.query_result.rows == rowShape
    * match typed(firstPage.query_result.rows) == employees.slice(0, 2)
    * match firstPage.query_status contains { status: 'COMPLETED', stored_row_count: '#(employees.length)' }
    * match firstPage.pagination.next_cursor == '#string'
    * match firstPage.backend == submitBackend
    * match secondPage.backend == submitBackend
    # more rows show only as next_cursor; truncated means content was cut that no page returns
    * match firstPage.query_result.truncated == false
    * match typed(secondPage.query_result.rows) == employees.slice(2, 4)
    * match secondPage.pagination.next_cursor == '#notpresent'

  Scenario: run_query and explain_query refuse a one-part namespace before anything is submitted
    * if (!platformAtLeast('4.2.0')) { karate.log('platform ' + platformVersion + ' predates the namespace check, skipping'); karate.abort() }
    # a namespace names a catalog and a namespace; a one-part value failed or ran somewhere other than the caller meant.
    # The refusal comes before any submit, so no compute is needed
    * def callTool = function(name, args, allowToolError){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: args, allowToolError: !!allowToolError }) }
    * def runDenied = callTool('run_query', { domain: domain, sql: 'SELECT 1', namespace: 'default', inline_row_limit: 1 }, true)
    * def explainDenied = callTool('explain_query', { domain: domain, sql: 'SELECT 1', namespace: 'default' }, true)
    * def denials = ([runDenied, explainDenied])
    * match each denials contains deep { result: { isError: true }, structuredContent: { code: 'denied.invalid_input', message: '#? _.includes("catalog.namespace")', details: { argument: 'namespace', query_id: '#notpresent' } } }

  Scenario: run_query runs a query in a catalog.namespace pair
    * def sqlCompute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    * if (isRemotePlane(sqlCompute.computeDataPlane)) { karate.log('compute is on a remote plane, skipping'); karate.abort() }
    # the run's own database, not spark_catalog.default, which a new session already starts in
    * def data = karate.callSingle('classpath:iomete/tests/sql/setup/test-data.feature', { domain: domain })
    * def parts = data.database.split('.')
    * def callTool = function(name, args){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: args }) }
    * def args = { domain: '#(domain)', compute_cluster: '#(sqlCompute.computeName)', sql: 'SELECT current_catalog() AS cat, current_database() AS db', namespace: '#(data.database)', inline_row_limit: 1 }
    * def response = callTool('run_query', args)
    * def query = response.structuredContent.value
    # on v2 the reply can come before the query completed, so the rows are always read from the stored result
    * def finalStatus = query.query_status == 'COMPLETED' ? 'COMPLETED' : read('classpath:iomete/helpers/mcp/wait-query-finished.js')(domain, query.query_id)
    * match finalStatus == 'COMPLETED'
    * def page = callTool('get_query_result', { domain: domain, query_id: query.query_id, limit: 1 }).structuredContent.value
    * match page.query_result.rows == [{ cat: '#(parts[0])', db: '#(parts[1])' }]
