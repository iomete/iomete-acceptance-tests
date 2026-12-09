@lock=sql
Feature: SQL — query seeded tables (V2 API)

  Background:
    * url baseUrl
    # seeds this run's database from setup/data/ fixtures, once per run
    * def testData = karate.callSingle('classpath:iomete/tests/sql/setup/test-data.feature', { domain: domain })
    * def computeName = testData.computeName
    * def database = testData.database
    * def employees = testData.employees
    * def runQuery = function(statement){ return karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { domain: domain, computeName: computeName, statement: statement }).result }

  Scenario: count all rows
    * def result = runQuery('SELECT COUNT(*) AS total FROM ' + database + '.employees')
    * match result.values == [ '#(employees.length)' ]

  Scenario: filter and order by
    * def result = runQuery("SELECT name FROM " + database + ".employees WHERE salary > 4000 ORDER BY name")
    * def expected = employees.filter(e => e.salary > 4000).map(e => e.name).sort()
    * match result.values == expected

  Scenario: result cells are raw by default and readable with cellFormat=display
    A read without cellFormat returns each cell in its stored form. cellFormat=display returns the DATE,
    the TIMESTAMP and the values of a struct as text, and a BIGINT and a wide DECIMAL as exact text.
    Skips below the release that carries cellFormat.

    # builds from main always run it; set to the first release that carries cellFormat
    * def cellFormatRelease = '4.2.0'
    * if (!platformAtLeast(cellFormatRelease)) { karate.log('cellFormat ships from ' + cellFormatRelease + ', skipping on ' + platformVersion); karate.abort() }
    * def statement = "SELECT DATE '2024-11-24' AS d, timestamp_micros(1732442400123456) AS t, named_struct('d', DATE '2024-11-24', 't', timestamp_micros(1732442400123456)) AS s"
    * def outcome = karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { domain: domain, computeName: computeName, statement: statement })
    * def resultPath = '/api/v2/domains/' + domain + '/sql/queries/' + outcome.queryId + '/result'
    # no cellFormat: a day count and epoch microseconds, also inside the struct
    * match outcome.result.values == [20051, 1732442400123456, { d: 20051, t: 1732442400123456 }]

    Given path resultPath
    And param cellFormat = 'display'
    When method get
    Then status 200
    And match response.values == ['2024-11-24', '2024-11-24 10:00:00.123456Z', { d: '2024-11-24', t: '2024-11-24 10:00:00.123456Z' }]

    # a BIGINT above 2^53 and a DECIMAL(38,9): text keeps every digit, a JSON number may not
    * def exactStatement = "SELECT CAST(9007199254740993 AS BIGINT) AS b, CAST(1234567890123456789.123456789 AS DECIMAL(38,9)) AS n"
    * def exactOutcome = karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { domain: domain, computeName: computeName, statement: exactStatement })
    * def exactPath = '/api/v2/domains/' + domain + '/sql/queries/' + exactOutcome.queryId + '/result'
    Given path exactPath
    And param cellFormat = 'display'
    When method get
    Then status 200
    And match response.values == ['9007199254740993', '1234567890123456789.123456789']

  Scenario: aggregate
    * def result = runQuery('SELECT MAX(salary) AS top FROM ' + database + '.employees')
    * def expected = Math.max.apply(null, employees.map(e => e.salary))
    * match result.values == [ '#(expected)' ]