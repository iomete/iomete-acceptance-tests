@ignore
Feature: Create (or reuse) an Interactive SQL (Doris) compute, start it, and wait until it answers SQL.
  Call it with:
    karate.call('classpath:iomete/helpers/compute/create-doris-compute.feature', { name: 'karate-doris-x-' + runId })
  Optional engineConfig holds the Doris settings, sent as given. A compute that already exists is
  reused as-is, so engineConfig only takes effect on the first create. Doris runs only on the
  default data plane, so the namespace is one on that plane. The driver node type sizes the
  frontend and the executor node type sizes the backend. The warm-up query runs as the Doris
  user (tests/sql/setup/doris-user.feature). Returns computeName and computeId.

  Scenario: get or create the compute, start it, and wait until a query completes
    * karate.callSingle('classpath:iomete/helpers/domain/ensure-domain.feature', { domain: domain })
    * def computeName = name
    * def engineConfig = karate.get('engineConfig')
    * def computePath = 'api/v2/domains/' + domain + '/compute'

    Given url baseUrl
    And path 'api/v3/domains/' + domain + '/namespaces'
    When method get
    Then status 200
    * def localNamespaces = response.filter(n => n.dataPlane == 'default' && n.namespace != 'iomete-system')
    * if (localNamespaces.length == 0) karate.fail('Doris computes run only on the default data plane, and domain ' + domain + ' has no namespace there')

    Given url baseUrl
    And path 'api/v1/bundles'
    And params { scope: 'OWNED', domain: '#(domain)' }
    When method get
    Then status 200
    * def bundle = response.items[0]
    And match bundle == '#notnull'

    * def picked = karate.call('classpath:iomete/helpers/compute/pick-node-types.feature', { preferredDriver: 'karate-doris-fe', preferredExecutor: 'karate-doris-be' })

    * def createRequest =
      """
      {
        name: '#(computeName)',
        description: 'compute for iomete-api-testing-suite, managed by iomete/helpers/compute/create-doris-compute.feature',
        engine: 'DORIS',
        namespace: '#(localNamespaces[0].namespace)',
        bundleId: '#(bundle.bundleId)',
        nodeTypes: { driver: '#(picked.driverNodeType)', executor: '#(picked.executorNodeType)', maxExecutors: 1, singleNodeDeployment: false },
        autoScale: { enabled: true, idleTimeoutInSeconds: 1800 },
        engineConfig: '##(engineConfig)'
      }
      """

    # 409 means it already exists; retried while a freshly installed platform answers 500
    * configure retry = { count: 20, interval: 6000 }
    Given url baseUrl
    And path computePath
    And request createRequest
    And retry until responseStatus < 500
    When method post
    * if (responseStatus != 201 && responseStatus != 409) karate.fail('creating Doris compute ' + computeName + ' answered ' + responseStatus + ': ' + redact(karate.toJson(response)))

    # the listing shows Spark computes unless asked for Doris
    Given url baseUrl
    And path computePath
    And param engine = 'DORIS'
    When method get
    Then status 200
    * def compute = response.items.find(c => c.name == computeName)
    * match compute == '#notnull'
    * def computeId = compute.id

    # The create deploys it, and a start on a starting or running compute is refused, which is fine.
    # After a stop, a start is refused (409) until the old pods are gone, so it is sent again meanwhile.
    * def startWhenDrained =
      """
      function() {
        var url = baseUrl + '/' + computePath + '/' + computeId + '/start';
        var headers = { 'X-API-Token': token, Authorization: 'Bearer ' + token };
        var deadline = java.lang.System.currentTimeMillis() + 10 * 60 * 1000;
        while (true) {
          var r = karate.http(url).headers(headers).post({});
          if (r.status < 300) return true;
          var read = karate.call('classpath:iomete/helpers/compute/get-compute.feature', { domain: domain, computeId: computeId });
          if (read.compute && read.compute.driverStatus != 'STOPPED') return true;
          if (r.status != 409 || java.lang.System.currentTimeMillis() > deadline) return 'starting Doris compute ' + computeName + ' answered ' + r.status + ': ' + redact(karate.toJson(r.body));
          java.lang.Thread.sleep(10000);
        }
      }
      """
    * def startFailure = startWhenDrained()
    * url baseUrl
    * if (startFailure !== true) karate.fail(startFailure)

    # ACTIVE once the frontend and the backend both report available; FAILED never recovers by itself
    * def waitUntilActive =
      """
      function() {
        var deadline = java.lang.System.currentTimeMillis() + 15 * 60 * 1000;
        var status = null;
        while (java.lang.System.currentTimeMillis() < deadline) {
          var read = karate.call('classpath:iomete/helpers/compute/get-compute.feature', { domain: domain, computeId: computeId });
          status = read.compute ? read.compute.driverStatus : 'HTTP ' + read.status;
          if (status == 'ACTIVE') return true;
          if (status == 'FAILED') return 'Doris compute ' + computeName + ' FAILED: ' + redact(String(read.compute.driverErrorMessage));
          java.lang.Thread.sleep(10000);
        }
        return 'Doris compute ' + computeName + ': not up after 15 min, last status ' + status;
      }
      """
    * def activeFailure = waitUntilActive()
    * if (activeFailure !== true) karate.fail(activeFailure)

    # ACTIVE can come before the frontend takes queries, so a fresh SELECT 1 is sent until one completes.
    # As the Doris user, since Doris refuses the name admin.
    * def dorisUser = karate.callSingle('classpath:iomete/tests/sql/setup/doris-user.feature', { domain: domain })
    * def waitUntilQueryable =
      """
      function() {
        var deadline = java.lang.System.currentTimeMillis() + 5 * 60 * 1000;
        var last = null;
        while (java.lang.System.currentTimeMillis() < deadline) {
          var o = karate.call('classpath:iomete/helpers/query/run-doris-query.feature', { domain: domain, userToken: dorisUser.userToken, computeName: computeName, statement: 'SELECT 1' });
          if (o.submitStatus == 200 && o.resultStatus == 200 && o.status == 'COMPLETED') return true;
          last = o.submitStatus != 200 ? 'submit ' + o.submitStatus + ': ' + karate.toJson(o.submitBody) : 'result ' + o.resultStatus + ', ' + o.status;
          karate.log('Doris compute ' + computeName + ' not answering SQL yet: ' + redact(last.substring(0, 300)));
          java.lang.Thread.sleep(5000);
        }
        return 'Doris compute ' + computeName + ': SELECT 1 still failing after 5 min, last: ' + redact(String(last));
      }
      """
    * def queryFailure = waitUntilQueryable()
    * if (queryFailure !== true) karate.fail(queryFailure)
