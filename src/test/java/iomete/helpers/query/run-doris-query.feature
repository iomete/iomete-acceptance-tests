@ignore
Feature: Run one statement on an Interactive SQL (Doris) compute through the V2 API (plumbing).
  An Interactive SQL query keeps no result: the user who ran it reads it once, while it runs, and
  that read ends it. So the result is read right after the submit, and the query is then polled
  until it has ended. It runs as the user whose token it gets, since Doris refuses the names root
  and admin (tests/sql/setup/doris-user.feature). Call it with:
    karate.call('classpath:iomete/helpers/query/run-doris-query.feature', { userToken: t, computeName: c, statement: s })
  It never fails on a status, so callers assert what they expect. Returns queryId, submitStatus,
  submitBody, and, when the submit was accepted, resultStatus, result (the /result body), status
  (the query's final status) and query (its final GET).

  Scenario: submit, read the result once, wait for the query to end
    * def queriesPath = '/api/v2/domains/' + domain + '/sql/queries'
    * def queryId = java.util.UUID.randomUUID().toString()
    * configure headers = { 'X-API-Token': '#(userToken)', Authorization: '#("Bearer " + userToken)' }

    Given url baseUrl
    And path queriesPath
    And request { statement: '#(statement)', clusterName: '#(computeName)', queryId: '#(queryId)' }
    When method post
    * def submitStatus = responseStatus
    * def submitBody = response
    * if (submitStatus != 200) karate.abort()

    Given url baseUrl
    And path queriesPath, queryId, 'result'
    When method get
    * def resultStatus = responseStatus
    * def result = response

    * configure retry = { count: 120, interval: 500 }
    Given url baseUrl
    And path queriesPath, queryId
    And retry until ['COMPLETED', 'FAILED', 'CANCELLED'].includes(response.status)
    When method get
    Then status 200
    * def status = response.status
    * def query = response
