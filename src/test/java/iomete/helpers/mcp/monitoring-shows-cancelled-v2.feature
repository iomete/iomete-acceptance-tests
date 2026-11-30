@ignore
Feature: Wait until iom-sql v2's Query Monitoring shows a query as CANCELLED (plumbing).
  On v2 the id MCP returned is the monitoring id. Call it with:
    karate.call('classpath:iomete/helpers/mcp/monitoring-shows-cancelled-v2.feature',
                { domain: domain, queryId: queryId })
  Fails the caller when the query is not CANCELLED within about 60 seconds, since the status can
  take a while to reach monitoring.

  Scenario: read the query until it is CANCELLED
    * url baseUrl
    * configure retry = { count: 30, interval: 2000 }
    Given path 'api/v2/domains', domain, 'sql/monitoring/queries', queryId
    And retry until response.status == 'CANCELLED'
    When method get
    Then status 200
    And match response.status == 'CANCELLED'
