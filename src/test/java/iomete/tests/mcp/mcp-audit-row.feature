@lock=stream
Feature: MCP server - every run_query call leaves one row in platform_event_logs, with the size of its result

  The server hands each tool call that has a user to the platform's event stream, which appends it to
  spark_catalog.iomete_system_db.platform_event_logs: service `iom-mcp-server`, action `tool:run_query`,
  and `__id__` equal to the call's `meta.trace_id`. An allowed call's payload says what it delivered in
  `result_summary` (`rows`, `bytes`, `truncated`); a denied call's payload has none, and neither has a call
  that returned before its query completed. `result_summary` ships from 4.2.0; older releases check the row only.
  Both scenarios call MCP as the suite's admin, then read the row back through the shared SQL compute.

  Rows arrive in batches, so each scenario waits up to 5 minutes. When the row never arrives it fails,
  it does not skip: nothing in the API says whether the server has an audit destination. It names the
  settings to check, `services.mcpServer.platformAudit.enabled` and `features.internalEventStream.enabled`.

  The denied scenario assumes the default `select_only` statement policy, and the table is created where
  nothing has, so both only run where the install allows platform changes.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.0.0')) { karate.log('MCP ships from 4.0.0, skipping on ' + platformVersion); karate.abort() }
    # MCP is off by default for customers
    * if (!mcpServerEnabled) { karate.log('MCP is off on this environment, skipping'); karate.abort() }
    * if (!platformChangesAllowed()) { karate.log('IOMETE_ALLOW_PLATFORM_CHANGES is not true, skipping: the audit table is created where missing, and a write is only denied under select_only'); karate.abort() }
    # the flag turns on the server and its /mcp route together, so a wrong answer here is a fault
    Given url mcpBaseUrl
    And path 'mcp', 'version'
    When method get
    Then status 200
    And match response.service == 'iom-mcp-server'
    * url baseUrl

    * def compute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    * if (isRemotePlane(compute.computeDataPlane)) { karate.log('shared compute is on a remote data plane, reading platform_event_logs there is not verified yet, skipping'); karate.abort() }
    # nothing creates the table, and the server's rows are lost until it exists
    * karate.callSingle('classpath:iomete/tests/ai/model-gateway/setup/platform-event-logs-table.feature', { domain: domain })

    * def callTool = function(name, args, allowToolError){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: args, allowToolError: !!allowToolError }) }
    # a table that does not exist, so a statement that got through would find nothing to change
    * def table = 'spark_catalog.default.karate_mcp_audit_' + runId.replace(/[^A-Za-z0-9_]/g, '_')

    # a JS loop, not `retry until`, so a read that fails while the table is missing is retried and its message kept
    * def waitForRow =
      """
      function(traceId, action) {
        var deadline = java.lang.System.currentTimeMillis() + 5 * 60 * 1000;
        var error = null;
        while (java.lang.System.currentTimeMillis() < deadline) {
          try {
            var rows = karate.call('classpath:iomete/helpers/audit/list-platform-events.feature', { computeName: compute.computeName, service: 'iom-mcp-server', ids: [traceId], actionPrefix: action }).rows;
            error = null;
            if (rows.length > 0) return rows[0];
            karate.log('platform_event_logs poll: no row yet for trace', traceId);
          } catch (e) {
            error = e;
            karate.log('platform_event_logs poll failed:', redact('' + e));
          }
          java.lang.Thread.sleep(10000);
        }
        var why = error ? 'the last read failed: ' + redact('' + error) : 'no row arrived';
        karate.fail('the MCP audit row for trace ' + traceId + ' is not in platform_event_logs after 5 min (' + why + '). Check the server runs with services.mcpServer.platformAudit.enabled and features.internalEventStream.enabled, and that the table exists');
      }
      """

    # waits on the query's status, then reads its result once: the call that delivers the rows
    * def waitFinished = read('classpath:iomete/helpers/mcp/wait-query-finished.js')
    * def waitForResult = function(queryId){ var s = waitFinished(domain, queryId); if (s != 'COMPLETED') karate.fail('query ' + queryId + ' ended ' + s); var page = callTool('get_query_result', { domain: domain, query_id: queryId, limit: 5 }); if (!page.structuredContent.value.query_complete) karate.fail('get_query_result did not deliver the completed result of ' + queryId); return page }

  Scenario: an allowed run_query leaves a row that says it returned 5 rows
    The row's `__id__` is the call's trace id. On v2 run_query can return before even this query runs;
    its row then carries no `result_summary`, and the five rows are on the row of the get_query_result
    call that delivered them.
    * def allowed = callTool('run_query', { domain: domain, compute_cluster: compute.computeName, sql: 'SELECT id FROM range(5)', inline_row_limit: 5 })
    * def traceId = allowed.structuredContent.meta.trace_id
    * match traceId == '#string'
    * def query = allowed.structuredContent.value
    * def inline = query.query_status == 'COMPLETED'
    * if (!inline) karate.log('run_query returned', query.query_status, 'before the query completed, so the five rows are checked on get_query_result')

    * def row = waitForRow(traceId, 'tool:run_query')
    * karate.log('MCP audit row:', redact(karate.pretty(row)))
    * match row contains { id: '#(traceId)', action: 'tool:run_query', success: true }
    * def payload = karate.fromString(row.payload)
    * match payload.decision == 'allow'

    * if (!platformAtLeast('4.2.0')) karate.log('platform ' + platformVersion + ' predates result_summary on the MCP audit row, so the size is not checked')
    * if (!platformAtLeast('4.2.0')) karate.abort()
    # a call that delivered no rows yet carries no size
    * def pending = inline ? {} : payload
    * match pending.result_summary == '#notpresent'
    * def fetched = inline ? null : waitForResult(query.query_id)
    * def sizedRow = inline ? row : waitForRow(fetched.structuredContent.meta.trace_id, 'tool:get_query_result')
    * if (!inline) karate.log('get_query_result audit row:', redact(karate.pretty(sizedRow)))
    * def sized = karate.fromString(sizedRow.payload)
    * match sized.decision == 'allow'
    * match sized.result_summary.rows == 5
    * assert sized.result_summary.bytes > 0
    * match sized.result_summary.truncated == false

  Scenario: a denied run_query leaves a deny row with no result size
    Dropping a table is refused by the default `select_only` policy before anything is submitted,
    so the row is a deny and has nothing to count.
    * def denied = callTool('run_query', { domain: domain, sql: 'DROP TABLE ' + table }, true)
    * match denied.structuredContent contains { code: 'denied.statement_policy' }
    * def traceId = denied.structuredContent.trace_id
    * match traceId == '#string'

    * def row = waitForRow(traceId, 'tool:run_query')
    * karate.log('MCP audit row:', redact(karate.pretty(row)))
    * match row contains { id: '#(traceId)', action: 'tool:run_query', success: false }
    * def payload = karate.fromString(row.payload)
    * match payload.decision == 'deny'
    * match payload.result_summary == '#notpresent'
