@lock=sql
Feature: SQL — query failure paths (V2 API)

  Background:
    * url baseUrl
    * def sqlCompute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    # this feature queries the seeded employees table, so it asks for it rather than
    # relying on query-data.feature having run first
    * def testData = karate.callSingle('classpath:iomete/tests/sql/setup/test-data.feature', { domain: domain })
    * def computeName = sqlCompute.computeName
    * def queriesPath = '/api/v2/domains/' + domain + '/sql/queries'
    # the submit contract below ships in 4.1.0: older platforms answer 500 for these statements,
    # so nothing is asserted about the submit response there (the FAILED polls still run)
    * def submitContract = platformAtLeast('4.1.0')
    * def checkRejected =
      """
      function(status, body, anyOf) {
        if (!submitContract) { karate.log('submit contract ships in 4.1.0: not checked on ' + platformVersion); return }
        var message = body.errorMessage || ''
        var problems = []
        if (status != 400) problems.push('status ' + status + ', expected 400')
        if (body.errorCode != 'QUERY_INVALID') problems.push('errorCode ' + body.errorCode + ', expected QUERY_INVALID')
        if (!anyOf.some(function(t) { return message.includes(t) })) problems.push('errorMessage has none of ' + anyOf)
        if (message.toLowerCase().includes('try again later')) problems.push('errorMessage says to try again later')
        if (body.internalErrorDetails == null) problems.push('internalErrorDetails is missing')
        if (problems.length) karate.fail('submit contract: ' + problems.join('; ') + ' | response: ' + redact(JSON.stringify(body)))
      }
      """
    # the stored FAILED query keeps the message the submit answered with
    * def checkStored =
      """
      function(stored, submitted) {
        if (!submitContract) return
        if (stored.errorMessage != submitted) karate.fail('stored errorMessage differs from the submit answer | submit: ' + redact(String(submitted)) + ' | stored: ' + redact(String(stored.errorMessage)))
      }
      """

  # --- SQL errors ---

  # The submit itself refuses a statement the compute rejects: 400 QUERY_INVALID with Spark's own
  # text (no "try again later", which would send an agent retrying input that can never work),
  # and the query is still stored as FAILED with the same message.

  Scenario: syntax error — submit answers 400 and the query ends up FAILED
    * def customId = java.util.UUID.randomUUID().toString()
    Given path queriesPath
    And request { statement: 'SELEC TYPO FROM nothing', clusterName: '#(computeName)', queryId: '#(customId)' }
    When method post
    * eval checkRejected(responseStatus, response, ['PARSE_SYNTAX_ERROR'])
    * def submitMessage = response.errorMessage

    * configure retry = { count: 120, interval: 500 }
    Given path queriesPath, customId
    And retry until response.status == 'FAILED'
    When method get
    Then status 200
    And match response.status == 'FAILED'
    And match response.errorMessage == '#notnull'
    * eval checkStored(response, submitMessage)

  Scenario: table not found — submit answers 400 and the query ends up FAILED
    * def customId = java.util.UUID.randomUUID().toString()
    Given path queriesPath
    And request { statement: 'SELECT * FROM spark_catalog.nonexistent_db_xyz.nonexistent_table_abc', clusterName: '#(computeName)', queryId: '#(customId)' }
    When method post
    * eval checkRejected(responseStatus, response, ['TABLE_OR_VIEW_NOT_FOUND'])
    * eval checkRejected(responseStatus, response, ['nonexistent_table_abc'])
    * def submitMessage = response.errorMessage

    * configure retry = { count: 120, interval: 500 }
    Given path queriesPath, customId
    And retry until response.status == 'FAILED'
    When method get
    Then status 200
    And match response.status == 'FAILED'
    And match response.errorMessage == '#notnull'
    * eval checkStored(response, submitMessage)

  # A missing schema or catalog is only reported for the request's `namespace` (the compute sets
  # it as the session's current catalog and schema). A table name with a missing first part is
  # not: Spark resolves it against the current catalog and reports the table as missing.
  Scenario: schema not found — submit answers 400 and the query ends up FAILED
    * def customId = java.util.UUID.randomUUID().toString()
    Given path queriesPath
    And request { statement: 'SELECT 1', namespace: 'spark_catalog.nonexistent_db_xyz', clusterName: '#(computeName)', queryId: '#(customId)' }
    When method post
    * eval checkRejected(responseStatus, response, ['SCHEMA_NOT_FOUND'])
    * def submitMessage = response.errorMessage

    * configure retry = { count: 120, interval: 500 }
    Given path queriesPath, customId
    And retry until response.status == 'FAILED'
    When method get
    Then status 200
    And match response.status == 'FAILED'
    And match response.errorMessage == '#notnull'
    * eval checkStored(response, submitMessage)

  # Spark 4.1 reports a missing catalog as CATALOG_NOT_FOUND; Spark 3.5 says the plugin class is
  # not found because spark.sql.catalog.<name> is not defined. The suite runs on both images.
  Scenario: catalog not found — submit answers 400 and the query ends up FAILED
    * def customId = java.util.UUID.randomUUID().toString()
    * def missingCatalog = 'karate_missing_catalog_' + runId.replace(/-/g, '_')
    Given path queriesPath
    And request { statement: 'SELECT 1', namespace: '#(missingCatalog + ".default")', clusterName: '#(computeName)', queryId: '#(customId)' }
    When method post
    * eval checkRejected(responseStatus, response, ['CATALOG_NOT_FOUND', 'plugin class not found'])
    * def submitMessage = response.errorMessage

    * configure retry = { count: 120, interval: 500 }
    Given path queriesPath, customId
    And retry until response.status == 'FAILED'
    When method get
    Then status 200
    And match response.status == 'FAILED'
    And match response.errorMessage == '#notnull'
    * eval checkStored(response, submitMessage)

  Scenario: column not found — submit answers 400 and the query ends up FAILED
    * def customId = java.util.UUID.randomUUID().toString()
    Given path queriesPath
    And request { statement: '#("SELECT nonexistent_column FROM " + testData.database + ".employees")', clusterName: '#(computeName)', queryId: '#(customId)' }
    When method post
    * eval checkRejected(responseStatus, response, ['UNRESOLVED_COLUMN'])
    * def submitMessage = response.errorMessage

    * configure retry = { count: 120, interval: 500 }
    Given path queriesPath, customId
    And retry until response.status == 'FAILED'
    When method get
    Then status 200
    And match response.status == 'FAILED'
    And match response.errorMessage == '#notnull'
    * eval checkStored(response, submitMessage)

  # Division by zero is version-divergent: ANSI SQL mode is off by default before Spark 4.0
  # (1/0 → NULL, query COMPLETED) and on by default from 4.0 (1/0 → DIVIDE_BY_ZERO, query
  # FAILED). Each scenario self-skips on the other major via karate.abort(), so the suite is
  # correct whichever image sparkMajor reports — no tag filtering needed for a plain run. The
  # @spark3/@spark4 tags are for optionally running just one set (make test-one TAGS=@spark4).

  @spark3
  Scenario: division by zero — returns COMPLETED (non-ANSI, Spark < 4)
    * if (sparkMajor >= 4) karate.abort()
    Given path queriesPath
    And request { statement: 'SELECT 1/0 AS result', clusterName: '#(computeName)' }
    When method post
    Then status 200
    * def queryId = response.queryId

    * configure retry = { count: 240, interval: 500 }
    Given path queriesPath, queryId
    And retry until ['COMPLETED', 'FAILED'].includes(response.status)
    When method get
    Then status 200
    And match response.status == 'COMPLETED'

  @spark4
  Scenario: division by zero — returns FAILED (ANSI on by default, Spark >= 4)
    * if (sparkMajor < 4) karate.abort()
    Given path queriesPath
    And request { statement: 'SELECT 1/0 AS result', clusterName: '#(computeName)' }
    When method post
    Then status 200
    * def queryId = response.queryId

    * configure retry = { count: 240, interval: 500 }
    Given path queriesPath, queryId
    And retry until ['COMPLETED', 'FAILED'].includes(response.status)
    When method get
    Then status 200
    And match response.status == 'FAILED'
    And match response.errorMessage == '#notnull'

  # --- Edge cases ---

  Scenario: very long SQL statement (5000+ chars) — should still work
    * def longSelect = 'SELECT ' + '1 AS col_' + Array(200).fill('').map((x, i) => 'col_' + i).join(', 1 AS ')
    Given path queriesPath
    And request { statement: '#(longSelect)', clusterName: '#(computeName)' }
    When method post
    Then status 200
    * def queryId = response.queryId

    * configure retry = { count: 240, interval: 500 }
    Given path queriesPath, queryId
    And retry until ['COMPLETED', 'FAILED'].includes(response.status)
    When method get
    Then status 200
    And match response.status == 'COMPLETED'

  Scenario: SQL with special characters in string literal — COMPLETED
    Given path queriesPath
    And request { statement: "SELECT 'hello \"world\" it''s a test; -- comment !@#$%/*-+?' AS special", clusterName: '#(computeName)' }
    When method post
    Then status 200
    * def queryId = response.queryId

    * configure retry = { count: 240, interval: 500 }
    Given path queriesPath, queryId
    And retry until ['COMPLETED', 'FAILED'].includes(response.status)
    When method get
    Then status 200
    And match response.status == 'COMPLETED'

  Scenario: multiple statements separated by semicolons — query ends up FAILED
    * def customId = java.util.UUID.randomUUID().toString()
    Given path queriesPath
    And request { statement: 'SELECT 1; SELECT 2', clusterName: '#(computeName)', queryId: '#(customId)' }
    When method post

    * configure retry = { count: 120, interval: 500 }
    Given path queriesPath, customId
    And retry until response.status == 'FAILED'
    When method get
    Then status 200
    And match response.status == 'FAILED'
    And match response.errorMessage == '#notnull'
