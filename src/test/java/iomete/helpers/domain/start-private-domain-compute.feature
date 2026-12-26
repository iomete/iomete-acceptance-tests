@ignore
Feature: Start a compute in a private domain, in a namespace no other domain holds (helper).
  A private domain has no namespace at first, and may take neither one another domain holds nor the
  platform's own release namespace. So this needs a spare one on the local plane (the all-in-one's
  `spark-private`); a feature that calls it takes `@lock=namespace,spark`. No admin may manage the compute,
  so it is created as the domain's owner. delete-private-domain.feature removes it and releases the namespace.
  Call it with:
    karate.call('classpath:iomete/helpers/domain/start-private-domain-compute.feature',
                { privateDomain: d, ownerHeaders: h, computeName: c, description: 'managed by iomete/tests/...' })
  Returns:
    namespace  the namespace taken, null when none was free (nothing is started then); with
               IOMETE_REQUIRE_FREE_NAMESPACE=true that fails instead
    computeId  the compute's id, once its driver is ACTIVE and an executor runs; it can still
               answer "not ready" to its first queries

  Scenario: take a free namespace, start the compute there and wait for its driver and executor
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * def computeId = null

    # a namespace no domain holds, on the local plane; an overlapping run may take one first
    * configure headers = adminHeaders
    Given url baseUrl
    And path 'api/v1/admin/namespaces'
    When method get
    Then status 200
    # iom-cluster lists the release namespace last; 4.0.3 still offered it to private domains
    * def releaseNamespace = response[response.length - 1]
    Given path 'api/v2/admin/namespaces'
    And param assignableTo = privateDomain
    When method get
    Then status 200
    * def free = response.filter(n => n.dataPlane == 'default' && n.namespace != releaseNamespace)
    * def requireFree = java.lang.System.getenv('IOMETE_REQUIRE_FREE_NAMESPACE') == 'true'
    * def takeFirst =
      """
      function(list) {
        for (var i = 0; i < list.length; i++) {
          var res = karate.http(baseUrl + '/api/v3/domains/' + privateDomain + '/namespaces').headers(adminHeaders).post({ namespace: list[i].namespace, dataPlane: 'default' });
          if (res.status == 200) return list[i].namespace;
          if (res.status != 409) karate.fail('assigning free namespace ' + list[i].namespace + ' answered ' + res.status + ' ' + karate.toString(res.body));
        }
        return null;
      }
      """
    * def namespace = takeFirst(free)
    * url baseUrl
    * if (!namespace && requireFree) karate.fail('IOMETE_REQUIRE_FREE_NAMESPACE is true, but no namespace on the local plane was free for a private domain')
    * if (!namespace) karate.log('no namespace on the local plane is free for a private domain')
    * if (!namespace) karate.abort()

    # Without dev mode a private domain needs a Spark image that sends its domain token, so a tag the
    # platform does not list as released is swapped for one it does, of the closest Spark line
    * def platformImage =
      """
      function() {
        var res = karate.http(baseUrl + '/api/v1/docker/spark/versions?appType=python').headers(adminHeaders).get();
        if (res.status != 200) karate.fail('listing the Spark versions answered ' + res.status);
        var releasedImages = res.body.filter(i => /-v\d+(-rc\d+)?$/.test(i));
        if (releasedImages.some(i => i.split(':').pop() == sparkTag)) return sparkImage;
        var ofLine = prefix => releasedImages.filter(i => i.split(':').pop().indexOf(prefix) == 0);
        var patch = ofLine(sparkTag.split('-')[0] + '-');
        var minor = ofLine(sparkTag.split('.').slice(0, 2).join('.') + '.');
        var pool = patch.length > 0 ? patch : (minor.length > 0 ? minor : releasedImages);
        return pool.length > 0 ? pool[pool.length - 1] : sparkImage;
      }
      """
    * def computeImage = adminManagedDomainsAllowed ? sparkImage : platformImage()
    * if (computeImage != sparkImage) karate.log('compute ' + computeName + ' runs ' + computeImage + ' instead of ' + sparkImage + ', which this platform does not list as released')
    * url baseUrl

    # the owner starts a compute in that namespace, on the suite's small node types
    * def picked = karate.call('classpath:iomete/helpers/compute/pick-node-types.feature', { preferredDriver: 'karate-driver', preferredExecutor: 'karate-exec' })
    * configure headers = ownerHeaders
    Given path 'api/v1/bundles'
    And params { scope: 'OWNED', domain: '#(privateDomain)' }
    When method get
    Then status 200
    * def bundle = response.items[0]
    * match bundle == '#notnull'
    Given path 'api/v2/domains', privateDomain, 'compute'
    And request { name: '#(computeName)', description: '#(description)', image: '#(computeImage)', namespace: '#(namespace)', bundleId: '#(bundle.bundleId)', nodeTypes: { driver: '#(picked.driverNodeType)', executor: '#(picked.executorNodeType)', maxExecutors: 1, singleNodeDeployment: false }, autoScale: { enabled: true, idleTimeoutInSeconds: 1800 } }
    When method post
    Then status 201
    # the id from the list, as create-compute.feature reads it
    Given path 'api/v2/domains', privateDomain, 'compute'
    When method get
    Then status 200
    * def created = response.items.find(c => c.name == computeName)
    * match created == '#notnull'
    * def computeId = created.id

    # up to 10 minutes for the driver and its executor
    * def startedMs = java.lang.System.currentTimeMillis()
    * def computePath = baseUrl + '/api/v2/domains/' + privateDomain + '/compute/' + computeId
    * def waitActive =
      """
      function() {
        var status = null;
        for (var i = 0; i < 60; i++) {
          var res = karate.http(computePath).headers(ownerHeaders).get();
          var executors = res.status == 200 ? res.body.executorsState : null;
          status = res.status == 200 ? res.body.driverStatus + ', ' + (executors ? executors.RUNNING || 0 : 0) + ' executor(s) running' : 'HTTP ' + res.status;
          if (res.status == 200 && res.body.driverStatus == 'ACTIVE' && (!executors || executors.RUNNING > 0)) return status;
          java.lang.Thread.sleep(10000);
        }
        // the diagnostics read the compute with the owner's headers, configured above
        var why = 'compute ' + computeName + ' in ' + privateDomain + ' not up after 10 min, last status ' + status;
        try { karate.call('classpath:iomete/helpers/compute/log-compute-diagnostics.feature', { domain: privateDomain, computeId: computeId, computeName: computeName, why: why, since: startedMs }); } catch (e) { karate.log('diagnostics failed: ' + e); }
        karate.fail(why);
      }
      """
    * def computeStatus = waitActive()
    * url baseUrl
