@lock=spark
Feature: MCP server - run_query refuses an unknown domain, a missing compute and a stopped compute

  Each refusal is denied before anything is submitted, so the reply carries no query to point at and
  nothing runs on any compute. All three answer `denied.invalid_input` with the argument that was
  refused and the tool that lists the valid ones (`list_domains`, `list_compute_clusters`). A missing
  compute does not list active clusters; a stopped one names the active ones in its message text.
  The stopped compute is a fixture of its own (setup/stopped-compute.feature) that stays STOPPED.
  The shared SQL compute is the stopped refusal's expected alternative: it is ACTIVE once its setup ran.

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
    * def callTool = function(name, args, allowToolError){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: args, allowToolError: !!allowToolError }) }
    # names with the run id, so they can never exist
    * def missingDomain = 'karate-no-domain-' + runId
    * def missingCompute = 'karate-no-compute-' + runId

  Scenario: run_query refuses a domain that does not exist
    # one row on every call, so a lowered MCP_MAX_ROWS cap never denies it before the target is checked
    * def denied = callTool('run_query', { domain: missingDomain, compute_cluster: missingCompute, sql: 'SELECT 1', inline_row_limit: 1 }, true)
    * match denied.result.isError == true
    * match denied.structuredContent contains { code: 'denied.invalid_input', message: 'Domain is not accessible to the signed-in user.' }
    * match denied.structuredContent.details contains { argument: 'domain', value: '#(missingDomain)', discovery_tool: 'list_domains' }
    # denied before submission, so no query exists to point at
    * match denied.structuredContent.details.query_id == '#notpresent'

  Scenario: run_query refuses a compute that does not exist
    * def denied = callTool('run_query', { domain: domain, compute_cluster: missingCompute, sql: 'SELECT 1', inline_row_limit: 1 }, true)
    * match denied.result.isError == true
    * match denied.structuredContent contains { code: 'denied.invalid_input', message: 'Compute Cluster is not accessible to the signed-in user.' }
    * match denied.structuredContent.details contains { argument: 'compute_cluster', value: '#(missingCompute)', discovery_tool: 'list_compute_clusters' }
    * match denied.structuredContent.details.query_id == '#notpresent'

  Scenario: run_query refuses a stopped compute and names an active one
    # outside a run-owned domain the fixture outlives the run, so it takes the platform-changes gate there
    * def skipStopped = !domainOwnedByRun && !platformChangesAllowed()
    * if (skipStopped) karate.log('IOMETE_ALLOW_PLATFORM_CHANGES is not true, skipping: outside a run-owned domain the stopped compute outlives the run')
    * if (skipStopped) karate.abort()
    * def stopped = karate.callSingle('classpath:iomete/tests/mcp/setup/stopped-compute.feature', { domain: domain })
    * def active = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    * def denied = callTool('run_query', { domain: domain, compute_cluster: stopped.computeName, sql: 'SELECT 1', inline_row_limit: 1 }, true)
    * match denied.result.isError == true
    * match denied.structuredContent.code == 'denied.invalid_input'
    # other computes may be active too, so only the shared one is looked for
    * match denied.structuredContent.message contains 'Compute Cluster is STOPPED; only an ACTIVE Compute Cluster can be used. Active alternatives: '
    * match denied.structuredContent.message contains active.computeName + ' (' + active.computeId + ')'
    * match denied.structuredContent.details contains { argument: 'compute_cluster', value: '#(stopped.computeName)', discovery_tool: 'list_compute_clusters' }
    # an explicit compute never falls back to another, so nothing was submitted
    * match denied.structuredContent.details.query_id == '#notpresent'
