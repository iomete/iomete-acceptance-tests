@lock=namespace,spark
Feature: Private domain compute, its query results stay in the domain's folder and a shared catalog is read-only

  Two things a compute does differently in a private domain, checked on one compute, since each
  needs a namespace no domain holds:
  - its query results go to a storage folder of the domain's own, not the one all other domains share
  - it reads a global catalog an admin granted the domain, but cannot change anything in it

  The shared catalog holds a real table, so it needs a bucket of its own with working keys: a catalog
  granted to a private domain cannot be in the platform's bucket. Skips unless IOMETE_STORAGE_ENDPOINT,
  IOMETE_STORAGE_BUCKET, IOMETE_STORAGE_ACCESS_KEY and IOMETE_STORAGE_SECRET_KEY are set, and where no
  namespace is free, unless IOMETE_REQUIRE_FREE_NAMESPACE=true makes that fail. Skips before 4.2.0.

  Not tested here: a compute that was already running when the platform was upgraded, which keeps
  using the shared results folder until it is restarted.

  Background:
    * url baseUrl
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * if (!platformAtLeast('4.2.0')) karate.log('platform ' + platformVersion + ' predates private domains\' own results folder and read-only shared catalogs, skipping')
    * if (!platformAtLeast('4.2.0')) karate.abort()
    * def privateDomainsFlag = karate.callSingle('classpath:iomete/helpers/settings/enable-private-domains.feature')
    * if (!privateDomainsFlag.enabled && privateDomainsFlag.flagKnown && java.lang.System.getenv('IOMETE_PRIVATE_DOMAINS_SET_FLAG') == 'true') karate.fail('IOMETE_PRIVATE_DOMAINS_SET_FLAG is true, but private domains are still off: turn on features.privateDomains.enabled in the install values')
    * if (!privateDomainsFlag.enabled) karate.log('private domains cannot be created on this target, skipping')
    * if (!privateDomainsFlag.enabled) karate.abort()

    * def getenv = function(name){ return java.lang.System.getenv(name) || null }
    * def storageSettings = ['IOMETE_STORAGE_ENDPOINT', 'IOMETE_STORAGE_BUCKET', 'IOMETE_STORAGE_ACCESS_KEY', 'IOMETE_STORAGE_SECRET_KEY']
    * def missing = storageSettings.filter(k => !getenv(k)).join(', ')
    # in CI, a target with a namespace for this has the bucket too, so a missing one is a mistake there
    * def requireFree = getenv('IOMETE_REQUIRE_FREE_NAMESPACE') == 'true'
    * if (missing && requireFree && getenv('GITHUB_ACTIONS') == 'true') karate.fail('the test bucket is not configured, missing: ' + missing)
    * if (missing) karate.log('no test bucket configured, missing: ' + missing + ', skipping')
    * if (missing) karate.abort()

    # fills the shared catalog, from an admin-managed domain
    * def sqlCompute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    * if (isRemotePlane(sqlCompute.computeDataPlane)) karate.log('compute ' + sqlCompute.computeName + ' is on remote data plane ' + sqlCompute.computeDataPlane + ', which may not reach the test bucket, skipping')
    * if (isRemotePlane(sqlCompute.computeDataPlane)) karate.abort()

  Scenario: results land in the domain's own folder, and a granted global catalog can be read but not changed
    The results are fetched and exported in full first. For the catalog, an access policy allows every
    user everything, so only the domain's compute being read-only there can refuse the create, the
    alter and the drop. The admin-managed domain then still sees the table as it was.

    # per attempt: a deleted domain keeps its id reserved, and Spark caches a loaded catalog by name
    # ends in `n`, so a feature in the `api` lane that starts in the same millisecond gets another name
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36) + 'n'
    * def privateDomain = 'karate-priv-' + runId + '-' + suffix
    * def ownerUser = 'karate-priv-owner-' + runId + '-' + suffix
    * def computeName = 'karate-priv-rs-' + runId
    * def catalogName = 'karate_shared_' + runId + '_' + suffix
    * def policyName = 'karate-shared-' + runId + '-' + suffix
    * def catalogsPath = 'api/v1/admin/spark/settings/catalogs'
    * def database = catalogName + '.karate_shared_db'
    * def table = database + '.employees'
    # exists only when a create that must be refused got through
    * def refusedTable = database + '.karate_refused'
    * def databaseCreated = false

    * def runStatement = read('classpath:iomete/helpers/query/run-statement.js')
    * def asAdmin = function(statement, retryWhile) { return runStatement({ baseUrl: baseUrl, domain: domain, computeName: sqlCompute.computeName, headers: adminHeaders, statement: statement, retryWhile: retryWhile }) }
    * def mustComplete = function(statement, outcome) { if (!outcome.completed) karate.fail('"' + statement + '" did not complete: ' + redact(outcome.error)); return outcome }

    # teardown: the private domain with its compute, namespace and owner first, then the shared
    # tables (PURGE, or their files stay in the bucket), the policy and the catalog
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        var step = function(label, fn) { try { fn(); } catch (e) { errors.push(label + ': ' + e); } };
        step('domain ' + privateDomain, function() {
          karate.call('classpath:iomete/helpers/domain/delete-private-domain.feature', { domain: privateDomain }).failed.forEach(f => errors.push(f));
        });
        if (databaseCreated) {
          ['DROP TABLE IF EXISTS ' + table + ' PURGE', 'DROP TABLE IF EXISTS ' + refusedTable + ' PURGE', 'DROP DATABASE IF EXISTS ' + database].forEach(s => step(s, function() { mustComplete(s, asAdmin(s)); }));
        }
        step('policy', function() { karate.call('classpath:iomete/helpers/security/delete-policy.feature', { kind: 'access', name: policyName }); });
        step('catalog', function() { karate.call('classpath:iomete/helpers/catalog/delete-catalog.feature', { catalogName: catalogName }); });
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

    # Step 1: a private domain, first, since only the platform can say which namespaces it may take.
    # With none, stop before making a catalog every admin sees
    * def priv = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(privateDomain)', owner: '#(ownerUser)' }
    * def ownerHeaders = priv.ownerHeaders
    * configure headers = adminHeaders
    Given path 'api/v2/admin/namespaces'
    And param assignableTo = privateDomain
    When method get
    Then status 200
    * def canStart = requireFree || response.some(n => n.dataPlane == 'default')
    * if (!canStart) karate.log('no namespace on the local plane is free for a private domain, skipping')
    * if (!canStart) karate.abort()

    # Step 2: an admin creates a global catalog in the test bucket, lets every user do anything in it,
    # and grants it to the run's own, admin-managed domain and to the private one
    * def catalogBody =
      """
      function() {
        return {
          name: catalogName,
          description: 'managed by iomete/tests/catalog/private-domain-results-and-shared-catalog.feature',
          lakehouseDir: privateCatalogDir(catalogName),
          catalogType: { type: 'iceberg', subtype: 'rest', classification: 'internal' },
          credentials: { endpoint: getenv('IOMETE_STORAGE_ENDPOINT'), accessKey: getenv('IOMETE_STORAGE_ACCESS_KEY'), secretKey: getenv('IOMETE_STORAGE_SECRET_KEY') }
        };
      }
      """
    Given path catalogsPath
    And request catalogBody()
    When method post
    Then status 200
    * def catalogDatabases = catalogName + '.*'
    * def allowAll = { name: '#(policyName)', description: 'iomete-api-testing-suite: access to one scenario\'s shared catalog', resources: [ { databases: ['#(catalogDatabases)'], tables: ['*'], columns: ['*'] } ], allowPolicyItems: [ { users: ['{USER}'], accesses: ['ALL'] } ] }
    * def policy = call read('classpath:iomete/helpers/security/create-policy.feature') { kind: 'access', policy: '#(allowAll)' }
    * def granted = call read('classpath:iomete/helpers/catalog/grant-catalog-to-domain.feature') { catalogName: '#(catalogName)', domain: '#(domain)' }
    * def shared = call read('classpath:iomete/helpers/catalog/grant-catalog-to-domain.feature') { catalogName: '#(catalogName)', domain: '#(privateDomain)' }

    # Step 3: the private domain's owner starts a compute, after the grant: a compute learns the
    # catalogs that exist when it starts. An overlapping run may have taken the namespace by now
    * def started = call read('classpath:iomete/helpers/domain/start-private-domain-compute.feature') { privateDomain: '#(privateDomain)', ownerHeaders: '#(ownerHeaders)', computeName: '#(computeName)', description: 'managed by iomete/tests/catalog/private-domain-results-and-shared-catalog.feature' }
    * if (!started.namespace) karate.log('no namespace on the local plane is free for a private domain, skipping')
    * if (!started.namespace) karate.abort()
    * def asOwner = function(statement, retryWhile) { return runStatement({ baseUrl: baseUrl, domain: privateDomain, computeName: computeName, headers: ownerHeaders, statement: statement, retryWhile: retryWhile }) }
    # it reports ACTIVE before it can run anything: the submit answers "not ready", or the query fails
    * def warm = mustComplete('SELECT 1', asOwner('SELECT 1', o => o.error.indexOf('not ready') >= 0 || o.error.startsWith('FAILED')))

    # Step 4: a large result is fetched and exported in full, and its files are in the domain's own
    # folder only. query-results-folder.feature shows the shared folder lists files when it has some
    * def stored = call read('classpath:iomete/helpers/query/large-result-folders.feature') { queryDomain: '#(privateDomain)', computeName: '#(computeName)', queryHeaders: '#(ownerHeaders)' }
    * if (!stored.listable) karate.log('not checking the results folder: the platform storage cannot be listed')
    * if (stored.listable && stored.domainFiles.length == 0) karate.fail('query ' + stored.queryId + ' of private domain ' + privateDomain + " has no result files in the domain's own folder; in the shared folder: " + stored.sharedFiles.length)
    * if (stored.listable && stored.sharedFiles.length > 0) karate.fail('query ' + stored.queryId + ' of private domain ' + privateDomain + ' has result files in the folder all domains share: ' + stored.sharedFiles.join(', '))

    # Step 5: the admin-managed domain fills a table in the shared catalog, and the private domain's
    # compute reads it. The shared SQL compute was running before the catalog existed, so it learns of
    # the policy and the catalog after a while (about 40s on Spark 4); only those two answers are retried
    * def lagging = ['Permission denied', 'REQUIRES_SINGLE_PART_NAMESPACE', '_LEGACY_ERROR_TEMP_1055']
    * def createDatabase = 'CREATE DATABASE IF NOT EXISTS ' + database
    * def made = mustComplete(createDatabase, asAdmin(createDatabase, o => lagging.some(m => o.error.indexOf(m) >= 0)))
    * def databaseCreated = true
    * def seed = ([ 'CREATE TABLE ' + table + ' (id INT, name STRING)', 'INSERT INTO ' + table + " VALUES (1, 'Ada'), (2, 'Grace')" ])
    * def seeded = seed.map(s => mustComplete(s, asAdmin(s)))
    * def expectedColumns = ['id', 'name']
    * def expectedRows = [1, 'Ada', 2, 'Grace']
    * def select = 'SELECT * FROM ' + table + ' ORDER BY id'
    * def readShared = mustComplete(select, asOwner(select))
    * match readShared.columns == expectedColumns
    * match readShared.values == expectedRows

    # Step 6: it cannot create, alter or drop a table there. Every statement runs before the check,
    # so one that got through does not hide the others
    * def refusal = "Catalog '" + catalogName + "' can't be changed"
    * def changes = ([ 'CREATE TABLE ' + refusedTable + ' (id INT)', 'ALTER TABLE ' + table + ' ADD COLUMN karate_refused INT', 'DROP TABLE ' + table ])
    * def outcomes = changes.map(s => ({ statement: s, outcome: asOwner(s) }))
    * def notRefused = outcomes.filter(o => o.outcome.completed || o.outcome.error.indexOf(refusal) < 0).map(o => o.statement + ' -> ' + (o.outcome.completed ? 'COMPLETED' : redact(o.outcome.error)))
    * if (notRefused.length > 0) karate.fail('expected "' + refusal + '" for each change, but: ' + notRefused.join('; '))

    # Step 7: nothing changed, as the admin-managed domain sees it. REFRESH, since that compute
    # would answer from its own cached copy of the table
    * def refresh = 'REFRESH TABLE ' + table
    * def refreshed = mustComplete(refresh, asAdmin(refresh))
    * def after = mustComplete(select, asAdmin(select))
    * match after.columns == expectedColumns
    * match after.values == expectedRows
    * def showTables = 'SHOW TABLES IN ' + database
    * def tables = mustComplete(showTables, asAdmin(showTables)).values
    * match tables contains 'employees'
    * match tables !contains 'karate_refused'
