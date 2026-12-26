@lock=doris
Feature: Interactive SQL (Doris) queries through the V2 SQL API

  Skips unless the platform turns Interactive SQL computes on (the dorisComputes flag, off by
  default). An Interactive SQL query keeps no result: the user who ran it reads it once, while it
  runs, and that read ends it. Every call runs as the Doris user, since Doris refuses the name
  admin and only the user who ran a query may read its result.

  Background:
    * if (!dorisComputesEnabled) { karate.log('Interactive SQL (Doris) computes are off on this platform (dorisComputes flag), skipping'); karate.abort() }
    * url baseUrl
    * def data = karate.callSingle('classpath:iomete/tests/sql/setup/doris-data.feature', { domain: domain })
    * def computeName = data.computeName
    * def userToken = data.userToken
    * configure headers = { 'X-API-Token': '#(userToken)', Authorization: '#("Bearer " + userToken)' }
    * def queriesPath = '/api/v2/domains/' + domain + '/sql/queries'
    * def monitoringPath = '/api/v2/domains/' + domain + '/sql/monitoring/queries'
    * def runDoris = function(statement) { return karate.call('classpath:iomete/helpers/query/run-doris-query.feature', { domain: domain, userToken: userToken, computeName: computeName, statement: statement }) }

  Scenario: the seeded Iceberg rows come back once, and the query shows in history and monitoring
    A second read of the result and the CSV export both answer 410, since nothing was kept.
    * def startMs = java.lang.System.currentTimeMillis()
    * def o = runDoris('SELECT name FROM ' + data.table + ' WHERE salary > 4000 ORDER BY name')
    * match o.submitStatus == 200
    * match o.resultStatus == 200
    * match o.status == 'COMPLETED'
    * def expected = data.employees.filter(e => e.salary > 4000).map(e => e.name).sort()
    * match o.result.values == expected

    Given path queriesPath, o.queryId, 'result'
    When method get
    Then status 410

    Given path queriesPath, o.queryId, 'result', 'export', 'csv'
    When method get
    Then status 410

    Given path queriesPath, 'search'
    And param start = startMs - 60000
    When method get
    Then status 200
    * def listed = response.find(q => q.queryId == o.queryId)
    * match listed contains { clusterName: '#(computeName)', status: 'COMPLETED', engine: 'DORIS' }

    * configure retry = { count: 10, interval: 2000 }
    Given path monitoringPath, o.queryId
    And retry until responseStatus == 200
    When method get
    Then status 200
    And match response contains { queryId: '#(o.queryId)', status: 'COMPLETED', computeCluster: '#(computeName)', domain: '#(domain)' }

  Scenario: a running query is cancelled, and monitoring records who cancelled it
    The query sleeps on the compute and is never read, so only the cancel ends it.
    Given path queriesPath
    And request { statement: 'SELECT sleep(60)', clusterName: '#(computeName)' }
    When method post
    Then status 200
    * def queryId = response.queryId
    * configure afterScenario = function() { karate.call('classpath:iomete/helpers/query/cancel-query-v2.feature', { domain: domain, queryId: queryId }) }
    And match response.status == 'RUNNING'

    Given path queriesPath, queryId
    When method delete
    Then assert responseStatus == 200 || responseStatus == 204

    * configure retry = { count: 30, interval: 1000 }
    Given path queriesPath, queryId
    And retry until response.status == 'CANCELLED'
    When method get
    Then status 200

    Given path monitoringPath, queryId
    And retry until responseStatus == 200 && response.status == 'CANCELLED'
    When method get
    Then status 200
    And match response.cancelledBy == '#notnull'

  Scenario: a write and a missing table are refused at submit, and both queries end FAILED
    An Interactive SQL compute only reads, so an INSERT is refused with the compute's own reason.
    * def refused =
      """
      function(statement, reason) {
        var o = runDoris(statement);
        if (o.submitStatus != 400 || o.submitBody.errorCode != 'QUERY_INVALID') karate.fail(statement + ' answered ' + o.submitStatus + ': ' + redact(karate.toJson(o.submitBody)));
        if (!String(o.submitBody.errorMessage).includes(reason)) karate.fail(statement + ' was refused without "' + reason + '": ' + redact(String(o.submitBody.errorMessage)));
        return o.queryId;
      }
      """
    * def writeId = refused('INSERT INTO ' + data.table + " VALUES (999, 'karate', 1.0)", 'read-only')
    * def missingId = refused('SELECT * FROM ' + data.table + '_missing', fixtures.dorisTable + '_missing')

    * configure retry = { count: 30, interval: 1000 }
    Given path queriesPath, writeId
    And retry until response.status == 'FAILED'
    When method get
    Then status 200

    Given path queriesPath, missingId
    And retry until response.status == 'FAILED'
    When method get
    Then status 200
