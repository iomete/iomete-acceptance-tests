@ignore
Feature: Wait until iom-sql v1's Query Monitoring shows a query as CANCELLED (plumbing).
  v1 keys a monitoring row by Spark's id, not by the id MCP returned, so the row is found by a
  marker unique to the query's SQL text. Spark's listener writes the cancel to the row itself.
  Call it with:
    karate.call('classpath:iomete/helpers/mcp/monitoring-shows-cancelled-v1.feature',
                { domain: domain, computeName: computeName, marker: marker })
  Fails the caller when the query's row does not read CANCELLED within about 60 seconds.

  Scenario: read the list until the row for the query is CANCELLED
    * def isCancelled = function(page){ var rows = (page && page.items) || []; return rows.length == 1 && rows[0].status == 'CANCELLED' }
    * url baseUrl
    * configure retry = { count: 30, interval: 2000 }
    Given path 'api/v1/domains', domain, 'sql/monitoring/queries'
    And param sqlText = marker
    And param computeCluster = computeName
    And param size = 20
    And retry until isCancelled(response)
    When method get
    Then status 200
