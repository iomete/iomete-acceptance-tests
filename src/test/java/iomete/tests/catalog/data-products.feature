@lock=namespace,spark
Feature: Data products, one private domain shares a table's columns with another until a date

  A private domain publishes views over its own tables as a product in the shared `data_products`
  catalog and grants it to another private domain, whose owners pick who reads it. The suite has no
  storage a private domain can fill, so the provider's catalog is a JDBC one that loops back to the
  shared SQL compute, like jdbc-catalog.feature, and its table is the suite's seeded one.
  Thrift is local-plane only, so this skips when that compute is on a remote plane.

  Querying from the consumer needs a compute of its own, in a namespace no domain holds, and
  Spark 4.2, the first line whose views are read without access to the table behind them. Without
  either, only that part is left out; IOMETE_REQUIRE_FREE_NAMESPACE=true makes a missing namespace fail.

  Background:
    * url baseUrl
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * if (!platformAtLeast('4.2.0')) karate.log('platform ' + platformVersion + ' predates data products, skipping')
    * if (!platformAtLeast('4.2.0')) karate.abort()
    * def privateDomainsFlag = karate.callSingle('classpath:iomete/helpers/settings/enable-private-domains.feature')
    * if (!privateDomainsFlag.enabled && privateDomainsFlag.flagKnown && java.lang.System.getenv('IOMETE_PRIVATE_DOMAINS_SET_FLAG') == 'true') karate.fail('IOMETE_PRIVATE_DOMAINS_SET_FLAG is true, but private domains are still off: turn on features.privateDomains.enabled in the install values')
    * if (!privateDomainsFlag.enabled) karate.log('private domains cannot be created on this target, skipping')
    * if (!privateDomainsFlag.enabled) karate.abort()
    * def dataProducts = karate.callSingle('classpath:iomete/helpers/settings/enable-data-products.feature')
    * if (!dataProducts.enabled) karate.log('data products are off on this target, skipping')
    * if (!dataProducts.enabled) karate.abort()

    * def testData = karate.callSingle('classpath:iomete/tests/sql/setup/test-data.feature', { domain: domain })
    * def sqlCompute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    * if (isRemotePlane(sqlCompute.computeDataPlane)) karate.log('compute ' + sqlCompute.computeName + ' is on remote data plane ' + sqlCompute.computeDataPlane + ', skipping')
    * if (isRemotePlane(sqlCompute.computeDataPlane)) karate.abort()

  Scenario: a domain shares a product, the other domain's reader queries it, and ending the grant stops that
    The view leaves the salary column out. The reader finds the product through the platform's
    Iceberg REST catalog, the way a compute does, and queries it from the consumer's compute.
    Once the provider ends the grant, both stop working while the compute still runs queries.

    # per attempt: a deleted domain keeps its id reserved, and Spark caches a loaded catalog by name
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def provider = 'karate-priv-' + runId + '-' + suffix + 'p'
    * def consumer = 'karate-priv-' + runId + '-' + suffix + 'c'
    * def reader = 'karate-priv-owner-' + runId + '-' + suffix + 'c'
    * def catalogName = 'karate_dp_' + runId + '_' + suffix
    * def product = 'karate_dp_' + runId + '_' + suffix
    * def computeName = 'karate-dp-' + runId

    # teardown: each domain with its products, catalogs, compute, namespace and users
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        [consumer, provider].forEach(d => {
          try {
            karate.call('classpath:iomete/helpers/domain/delete-private-domain.feature', { domain: d }).failed.forEach(f => errors.push(f));
          } catch (e) { errors.push('domain ' + d + ': ' + e); }
        });
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

    * def providerDomain = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(provider)', owner: '#("karate-priv-owner-" + runId + "-" + suffix + "p")' }
    * def consumerDomain = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(consumer)', owner: '#(reader)' }
    * def providerHeaders = providerDomain.ownerHeaders
    * def readerHeaders = consumerDomain.ownerHeaders

    # the shared SQL compute's own JDBC address, with the run's token as the password
    * configure headers = adminHeaders
    Given path 'api/v2/domains/' + domain + '/compute', sqlCompute.computeId
    When method get
    Then status 200
    # Spark quotes column names with double quotes over JDBC, which the other side reads as text by default
    * def quoting = '?spark.sql.ansi.enabled=true;spark.sql.ansi.doubleQuotedIdentifiers=true'
    * def jdbcUrl = response.endpoints.jdbc.replace('{host}', gatewayHostPort).replace('{ssl}', '' + gatewaySsl) + quoting
    Given path 'api/v1/user'
    When method get
    Then status 200
    * def tokenUser = response.id

    # the provider's catalog and product
    * configure headers = providerHeaders
    Given path 'api/v1/domains', provider, 'spark/settings/catalogs'
    And request
      """
      {
        name: '#(catalogName)',
        description: 'managed by iomete/tests/catalog/data-products.feature',
        catalogType: { type: 'jdbc', classification: 'external' },
        properties: [
          { key: 'url', value: '#(jdbcUrl)' },
          { key: 'user', value: '#(tokenUser)' },
          { key: 'password', value: '#(token)' },
          { key: 'driver', value: 'org.apache.hive.jdbc.HiveDriver' }
        ]
      }
      """
    When method post
    Then status 200

    # nobody reads a new catalog without a policy, its owner included, and only a reader may share
    * def databases = ([ catalogName + '.*' ])
    Given path 'api/v1/domains', provider, 'data-security/access-policies'
    And request { name: '#("karate-dp-" + runId + "-" + suffix)', resources: [ { databases: '#(databases)', tables: ['*'], columns: ['*'] } ], allowPolicyItems: [ { users: ['#(providerDomain.owner)'], groups: [], accesses: ['SELECT'] } ] }
    When method post
    Then status 201

    * def productsPath = 'api/v1/domains/' + provider + '/data-products'
    Given path productsPath
    And request { name: '#(product)', description: 'managed by iomete/tests/catalog/data-products.feature' }
    When method post
    Then status 201

    # over JDBC the seeded database is a plain name, without its catalog
    * def namespace = testData.database.split('.').pop()
    # the policy takes a while to apply (refused until then), and the platform's engine works out
    # the columns, which can be slow or busy at first
    * configure readTimeout = 120000
    * configure retry = { count: 40, interval: 5000 }
    Given path productsPath, product, 'views', 'employees'
    And request { source: { catalog: '#(catalogName)', namespace: '#(namespace)', table: 'employees' }, columns: [{ name: 'id' }, { name: 'name' }] }
    And retry until ![403, 404, 409, 503, 504].includes(responseStatus)
    When method put
    Then status 200
    And match response contains { name: 'employees', product: '#(product)' }

    # shared until next week
    * def validUntil = java.time.Instant.now().plusSeconds(7 * 24 * 3600).truncatedTo(java.time.temporal.ChronoUnit.SECONDS).toString()
    Given path productsPath, product, 'grants'
    And request { consumerDomainId: '#(consumer)', validUntil: '#(validUntil)' }
    When method post
    Then status 201
    And match response contains { product: '#(product)', consumerDomainId: '#(consumer)', status: 'ACTIVE' }
    * def grantId = response.id

    # the consumer's owner sees it and picks a reader, themselves
    * configure headers = readerHeaders
    * def grantedPath = 'api/v1/domains/' + consumer + '/data-product-grants'
    Given path grantedPath
    When method get
    Then status 200
    And match response == '#[1]'
    And match response[0] contains { product: '#(product)', providerDomainId: '#(provider)', validUntil: '#(validUntil)', status: 'ACTIVE' }
    Given path grantedPath, product, 'readers'
    And request { type: 'USER', name: '#(reader)' }
    When method post
    Then status 201

    # the reader finds the product and its view; the catalog learns of a pick within a minute
    * def catalogPath = 'catalogs/data_products/v1/namespaces'
    * def isListed = function(body) { return (body.namespaces || []).some(n => n[0] == product) }
    * configure retry = { count: 60, interval: 3000 }
    Given path catalogPath
    And retry until responseStatus == 200 && isListed(response)
    When method get
    Given path catalogPath, product, 'views'
    When method get
    Then status 200
    And match response.identifiers == [ { namespace: ['#(product)'], name: 'employees' } ]

    # the consumer's own compute, started after the pick so it has the product's catalogs
    * def sparkMinor = parseInt((sparkImage.substring(sparkImage.lastIndexOf(':') + 1).split('.')[1] || '0'), 10)
    * def readsViews = sparkMajor > 4 || (sparkMajor == 4 && sparkMinor >= 2)
    * if (!readsViews) karate.log('Spark ' + sparkMajor + '.' + sparkMinor + ' cannot read data product views, so the product is not queried')
    * def startArgs = { privateDomain: '#(consumer)', ownerHeaders: '#(readerHeaders)', computeName: '#(computeName)', description: 'managed by iomete/tests/catalog/data-products.feature' }
    * def started = readsViews ? karate.call('classpath:iomete/helpers/domain/start-private-domain-compute.feature', startArgs) : { namespace: null }
    * def queried = started.namespace != null
    * if (!queried) karate.log('no compute in the consumer domain, so the product is not queried')

    # runs a statement until its result passes the check. Each try submits a new query, since a
    # compute reports ACTIVE before it can run one and learns of a grant's change after a while
    * def queriesPath = baseUrl + '/api/v2/domains/' + consumer + '/sql/queries'
    * def runUntil =
      """
      function(statement, check) {
        var now = function() { return java.lang.System.currentTimeMillis(); };
        var deadline = now() + 5 * 60 * 1000;
        var last = null;
        while (now() < deadline) {
          var submitted = karate.http(queriesPath).headers(readerHeaders).post({ statement: statement, clusterName: computeName });
          last = { submitStatus: submitted.status, body: submitted.body };
          while (submitted.status == 200 && now() < deadline) {
            var path = queriesPath + '/' + submitted.body.queryId;
            var read = karate.http(path).headers(readerHeaders).get();
            last = { submitStatus: 200, status: read.body.status, body: read.body };
            var answer = last.status == 'COMPLETED' ? karate.http(path + '/result').headers(readerHeaders).get() : null;
            if (answer && answer.status == 200) last.result = answer.body;
            if (['COMPLETED', 'FAILED', 'CANCELLED'].includes(last.status)) break;
            java.lang.Thread.sleep(1000);
          }
          if (check(last)) return last;
          karate.log('query not as expected yet: ' + redact(karate.toString(last)));
          java.lang.Thread.sleep(5000);
        }
        karate.fail('"' + statement + '" did not give the expected result within 5 minutes, last: ' + redact(karate.toString(last)));
      }
      """
    * def select = 'SELECT * FROM data_products.' + product + '.employees ORDER BY id'
    * def completed = function(r) { return r.status == 'COMPLETED' && r.result != null }
    # result values are flattened row by row: [id1, name1, id2, name2, ...]
    * def sharedRows = testData.employees.flatMap(e => [e.id, e.name])
    * def rows = queried ? runUntil(select, completed).result.values : null
    * def compared = karate.match(rows, sharedRows)
    * if (queried && !compared.pass) karate.fail('the product answered other rows than the shared columns: ' + compared.message)

    # the provider ends the grant
    * url baseUrl
    * configure headers = providerHeaders
    Given path productsPath, product, 'grants', grantId
    When method delete
    Then status 204

    # it is gone from the consumer's list at once, and from the reader's catalog within a minute
    * configure headers = readerHeaders
    Given path grantedPath
    When method get
    Then status 200
    And match response == []
    Given path catalogPath
    And retry until responseStatus == 200 && !isListed(response)
    When method get

    # the same query is refused now, at the submit when the view no longer resolves, on a compute that still runs others
    # only a refusal of this product counts, not any failed query
    * def refused =
      """
      function(r) {
        var failed = r.status == 'FAILED' || (r.submitStatus >= 400 && r.submitStatus < 500);
        // only the error text: a failed query's body also holds the statement, with the product's name
        var text = '' + (r.body.errorMessage || '');
        return failed && text.includes(product) && /not.?found|no access|permission|denied/i.test(text);
      }
      """
    * if (queried) karate.log('refused: ' + redact(karate.toString(runUntil(select, refused))))
    * if (queried) runUntil('SELECT 1', completed)
