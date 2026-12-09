@lock=sql
Feature: SQL — query lifecycle (V2 API)

  Happy-path E2E test: submit → poll → fetch result.

  Background:
    * url baseUrl
    * def sqlCompute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    * def computeName = sqlCompute.computeName
    * def queriesPath = '/api/v2/domains/' + domain + '/sql/queries'

  Scenario: submit a query, poll until completed, fetch the result
    Given path queriesPath
    And request { statement: 'SELECT 1 AS one', clusterName: '#(computeName)' }
    When method post
    Then status 200
    And match response.queryId == '#string'
    * def queryId = response.queryId

    # poll status until the query reaches a terminal state
    * configure retry = { count: 360, interval: 500 }
    Given path queriesPath, queryId
    And retry until ['COMPLETED', 'FAILED', 'CANCELLED'].includes(response.status)
    When method get
    Then status 200
    And match response.status == 'COMPLETED'
    And match response.statement == 'SELECT 1 AS one'

    # fetch the result
    Given path queriesPath, queryId, 'result'
    When method get
    Then status 200
    And match response.status == 'COMPLETED'
    And match response.columns == [{ field: 'one', type: 'integer' }]
    And match response.values == [1]

  Scenario: read all stored rows, then a window of them
    A read with no parameters returns every stored row. A window returns only its rows and keeps the
    stored total in `dataCount`. Skips below the release that carries the window.

    # builds from main always run it; set to the first release that carries the window
    * def resultWindowRelease = '4.2.0'
    * if (!platformAtLeast(resultWindowRelease)) { karate.log('the V2 result window ships from ' + resultWindowRelease + ', skipping on ' + platformVersion); karate.abort() }
    * def range = function(from, to){ var out = []; for (var i = from; i < to; i++) out.push(i); return out }
    # iom-sql stores 100 rows unless the submit asks for more
    * def queryId = karate.call('classpath:iomete/helpers/query/submit-query-v2.feature', { domain: domain, statement: 'SELECT id FROM range(250) ORDER BY id', computeName: computeName, limit: 250 }).queryId
    * configure retry = { count: 360, interval: 500 }
    Given path queriesPath, queryId
    And retry until ['COMPLETED', 'FAILED', 'CANCELLED'].includes(response.status)
    When method get
    Then status 200
    And match response.status == 'COMPLETED'

    Given path queriesPath, queryId, 'result'
    When method get
    Then status 200
    And match response.dataCount == 250
    And match response.values == range(0, 250)

    Given path queriesPath, queryId, 'result'
    And param offset = 100
    And param limit = 50
    When method get
    Then status 200
    And match response.dataCount == 250
    And match response.values == range(100, 150)
