@lock=sql
Feature: SQL — the V2 schema browser matches a namespace by its exact name, whatever `_` it holds

  iom-sql asks the shared Arrow Flight schema server for a namespace's tables with a name
  pattern, where `_` stands for any one character. Unescaped, the name of `sales_eu` also pulled
  in the tables of `salesXeu` (since fixed). iom-sql also
  filters the rows by exact name, so a client never saw the lookalike's tables; this feature
  pins that contract on the main call, the V2 table listing, and on the table describe.

  The scenario creates two databases that differ only where the `_` sits, a table `t` in each
  with different columns, and a table only the lookalike has. Listing and describing the
  `_` database must show its own table and columns alone, and the lookalike must still list
  both of its tables.

  Not tested: a `%` in a name. Spark does not accept it in a database name, so none can be
  created here. And the broken-namespace error path, which cannot be staged reliably.

  Skips when ARROW_FLIGHT_FOR_DB_EXPLORER is off: every V2 schema endpoint answers 409 then.
  Also skips before platform 4.0.2, whose iom-sql does not yet filter the rows by exact name.

  Background:
    * url baseUrl
    * if (!arrowFlightDbExplorerEnabled) karate.log('ARROW_FLIGHT_FOR_DB_EXPLORER is off, V2 schema routes are not served here, skipping')
    * if (!arrowFlightDbExplorerEnabled) karate.abort()
    * if (!platformAtLeast('4.0.2')) karate.log('platform ' + platformVersion + ' predates the exact-name filter of the V2 schema listing, skipping')
    * if (!platformAtLeast('4.0.2')) karate.abort()
    # the shared SQL compute and this run's seeded database, once per run; the compute runs the DDL below
    * def testData = karate.callSingle('classpath:iomete/tests/sql/setup/test-data.feature', { domain: domain })
    * def computeName = testData.computeName
    * def catalogName = testData.database.split('.')[0]
    * def runQuery = function(statement){ return karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { domain: domain, computeName: computeName, statement: statement }).result }
    * def schemaPath = 'api/v2/domains/' + domain + '/sql/schema'
    # V2 caches its listings; these databases are new
    * def fresh = { forceRefresh: true }
    # the two databases differ only at the `_`: `_` matches the `x` of the second as a pattern
    * def dbUnderscore = 'karate_exact_' + runId + '_eu'
    * def dbLookalike = 'karate_exact_' + runId + 'xeu'
    * def underscoreFull = catalogName + '.' + dbUnderscore
    * def lookalikeFull = catalogName + '.' + dbLookalike

  Scenario: listing and describing a namespace with `_` in its name never returns its lookalike's tables
    # DROP DATABASE ... CASCADE leaves the tables behind in this catalog (setup/ddl-db.feature),
    # so the tables go first
    # each drop runs even when an earlier one fails (runQuery throws), and the failures are reported once at the end
    * def drops = (['DROP TABLE IF EXISTS ' + underscoreFull + '.t PURGE', 'DROP DATABASE IF EXISTS ' + underscoreFull, 'DROP TABLE IF EXISTS ' + lookalikeFull + '.t PURGE', 'DROP TABLE IF EXISTS ' + lookalikeFull + '.only_here PURGE', 'DROP DATABASE IF EXISTS ' + lookalikeFull])
    * def dropAll =
      """
      function() {
        var errors = [];
        for (var i = 0; i < drops.length; i++) {
          try { runQuery(drops[i]); } catch (e) { errors.push(drops[i] + ': ' + e); }
        }
        if (errors.length > 0) karate.fail('teardown failed:\n' + errors.join('\n'));
      }
      """
    * configure afterScenario = dropAll

    # ===== Setup =====
    # a cancelled run never reached afterScenario: start from clean databases
    * runQuery('DROP TABLE IF EXISTS ' + underscoreFull + '.t PURGE')
    * runQuery('DROP DATABASE IF EXISTS ' + underscoreFull)
    * runQuery('DROP TABLE IF EXISTS ' + lookalikeFull + '.t PURGE')
    * runQuery('DROP TABLE IF EXISTS ' + lookalikeFull + '.only_here PURGE')
    * runQuery('DROP DATABASE IF EXISTS ' + lookalikeFull)
    * runQuery('CREATE DATABASE ' + underscoreFull)
    * runQuery('CREATE DATABASE ' + lookalikeFull)
    * runQuery('CREATE TABLE ' + underscoreFull + '.t (id INT)')
    * runQuery('CREATE TABLE ' + lookalikeFull + '.t (id INT, extra STRING)')
    * runQuery('CREATE TABLE ' + lookalikeFull + '.only_here (id INT)')
    # the shared schema server can take a few seconds to see what the compute just created,
    # so the reads below wait for the tables
    * configure retry = { count: 10, interval: 3000 }

    # the schema server caches the catalog's namespace list (10 minutes on older ones), and a table
    # lookup does not refresh it: list the namespaces first, with forceRefresh, until both are in
    Given path schemaPath, 'catalogs', catalogName, 'namespaces'
    And params fresh
    And retry until responseStatus == 200 && response.map(n => n.namespace).includes(dbUnderscore) && response.map(n => n.namespace).includes(dbLookalike)
    When method get
    Then status 200

    # ===== 1. The `_` namespace lists its own table only =====
    Given path schemaPath, 'catalogs', catalogName, 'namespaces', dbUnderscore, 'tables'
    And params fresh
    And retry until responseStatus == 200 && response.map(t => t.name).includes('t')
    When method get
    Then status 200
    And match response.map(t => t.name) == ['t']
    And match response.map(t => t.namespace) == ['#(dbUnderscore)']

    # ===== 2. Describing its table returns its own columns, not the lookalike's =====
    Given path schemaPath, 'catalogs', catalogName, 'namespaces', dbUnderscore, 'tables', 't'
    And params fresh
    And retry until responseStatus == 200
    When method get
    Then status 200
    And match response.error == '##null'
    And match response.columns.map(c => c.name) == ['id']

    # ===== 3. The lookalike still lists both of its tables =====
    Given path schemaPath, 'catalogs', catalogName, 'namespaces', dbLookalike, 'tables'
    And params fresh
    And retry until responseStatus == 200 && response.length >= 2
    When method get
    Then status 200
    And match response.map(t => t.name).sort() == ['only_here', 't']

    # and its own `t` keeps its extra column
    Given path schemaPath, 'catalogs', catalogName, 'namespaces', dbLookalike, 'tables', 't'
    And params fresh
    When method get
    Then status 200
    And match response.columns.map(c => c.name) == ['id', 'extra']
