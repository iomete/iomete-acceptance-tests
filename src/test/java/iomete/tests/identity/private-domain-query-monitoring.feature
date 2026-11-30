@lock=api,spark
Feature: Private domain queries, missing from admin query monitoring

  A query run in a private domain is its owners' alone: no admin finds it in query monitoring,
  reads its SQL text or plan, or cancels it. Needs a namespace no domain holds (the all-in-one's
  `spark-private`), and skips without one unless IOMETE_REQUIRE_FREE_NAMESPACE is true. It takes
  `api` with `spark`, since the private domain namespace feature takes the same free namespace.
  Skips before 4.1.0.

  Background:
    * url baseUrl
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * if (!platformAtLeast('4.1.0')) karate.log('platform ' + platformVersion + ' predates hiding private domains from admin query monitoring, skipping')
    * if (!platformAtLeast('4.1.0')) karate.abort()
    * def privateDomainsFlag = karate.callSingle('classpath:iomete/helpers/settings/enable-private-domains.feature')
    * if (!privateDomainsFlag.enabled && privateDomainsFlag.flagKnown && java.lang.System.getenv('IOMETE_PRIVATE_DOMAINS_SET_FLAG') == 'true') karate.fail('IOMETE_PRIVATE_DOMAINS_SET_FLAG is true, but private domains are still off: turn on features.privateDomains.enabled in the install values (the rollout flag on older builds)')
    * if (!privateDomainsFlag.enabled) karate.log('private domains cannot be created on this target, skipping')
    * if (!privateDomainsFlag.enabled) karate.abort()

  Scenario: no admin finds, reads or cancels a private domain's query in query monitoring
    The owner's own monitoring finds the query, which proves it is there and the filters work.
    The super admin's and the Read-Only Admin's lists are empty, and reading the query or its
    plan is refused, as is the super admin's cancel, all with the same refusal.

    * def personas = karate.callSingle('classpath:iomete/helpers/user/admin-personas.feature').personas
    # per attempt: a deleted domain keeps its id reserved, and a retry runs under the same run id
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def privateDomain = 'karate-priv-' + runId + '-' + suffix
    * def ownerUser = 'karate-priv-owner-' + runId
    * def computeName = 'karate-priv-qm-' + runId
    # unique per attempt, so the admin's text search can only find this query
    * def marker = 'karate_private_' + runId + '_' + suffix

    # teardown: the compute (as the owner, no admin may), then the namespace, the domain and its
    # users through delete-private-domain.feature, which also removes a compute a cancel left
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        try {
          karate.call('classpath:iomete/helpers/domain/delete-private-domain.feature', { domain: privateDomain }).failed.forEach(f => errors.push(f));
        } catch (e) { errors.push('domain ' + privateDomain + ': ' + e); }
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

    * def priv = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(privateDomain)', owner: '#(ownerUser)' }
    * def ownerHeaders = priv.ownerHeaders
    * configure headers = adminHeaders

    # a namespace no domain holds, on the local plane; an overlapping run may take one first
    Given path 'api/v1/admin/namespaces'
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
    * if (!namespace) karate.log('no namespace on the local plane is free for a private domain, skipping')
    * if (!namespace) karate.abort()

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
    And request { name: '#(computeName)', description: 'managed by iomete/tests/identity/private-domain-query-monitoring.feature', image: '#(sparkImage)', namespace: '#(namespace)', bundleId: '#(bundle.bundleId)', nodeTypes: { driver: '#(picked.driverNodeType)', executor: '#(picked.executorNodeType)', maxExecutors: 1, singleNodeDeployment: false }, autoScale: { enabled: true, idleTimeoutInSeconds: 1800 } }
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

    # the owner runs a query. A compute reports ACTIVE before it can run anything: the submit
    # answers 500 "not ready", or the query fails, for a while. Both are retried until a 5-minute
    # wall-clock deadline, as create-compute.feature's warm-up does; any other answer fails at once
    * def statement = 'SELECT 1 AS ' + marker
    * def queriesPath = baseUrl + '/api/v2/domains/' + privateDomain + '/sql/queries'
    * def monitoringPath = baseUrl + '/api/v2/domains/' + privateDomain + '/sql/monitoring/queries/'
    * def runQuery =
      """
      function() {
        var now = function() { return java.lang.System.currentTimeMillis(); };
        var deadline = now() + 5 * 60 * 1000;
        var last = null;
        while (now() < deadline) {
          var submitted = karate.http(queriesPath).headers(ownerHeaders).post({ statement: statement, clusterName: computeName });
          var answer = redact(karate.toString(submitted.body));
          if (submitted.status == 200) {
            var id = submitted.body.queryId;
            while (now() < deadline) {
              var read = karate.http(monitoringPath + id).headers(ownerHeaders).get();
              last = read.status == 200 ? read.body.status : 'HTTP ' + read.status;
              if (last == 'COMPLETED') return id;
              if (last == 'FAILED' || last == 'CANCELLED') { last = last + ' ' + redact(karate.toString(read.body)); break; }
              java.lang.Thread.sleep(2000);
            }
          } else if (submitted.status == 500 && answer.indexOf('not ready') >= 0) {
            last = 'submit answered 500 ' + answer;
          } else {
            karate.fail('submitting the owner\'s query answered ' + submitted.status + ' ' + answer);
          }
          karate.log('the owner\'s query did not complete yet: ' + last);
          java.lang.Thread.sleep(3000);
        }
        karate.fail('the owner\'s query did not complete within 5 minutes of the compute reporting ACTIVE, last: ' + last);
      }
      """
    * def queryId = runQuery()
    * url baseUrl

    # the owner's list finds the query by id and by text (a retried submit adds rows with the same
    # text), so the filters below can find it too
    * def ownerFinds = function(filter) { var r = karate.http(baseUrl + '/api/v2/domains/' + privateDomain + '/sql/monitoring/queries?' + filter).headers(ownerHeaders).get(); return r.status == 200 ? r.body.total : -r.status }
    * assert ownerFinds('queryId=' + queryId) == 1
    * assert ownerFinds('sqlText=' + marker) >= 1
    * url baseUrl

    # the lists filtered to the domain, the query's id or its text are empty, and the query and its
    # plan are refused
    * configure headers = adminHeaders
    * def emptyList = function(b) { return b.total == 0 && b.items.length == 0 }
    * def refused = ({ status: 403, errorCode: 'FORBIDDEN', message: 'Domain ' + privateDomain + " is private (or that couldn't be checked); admins cannot do this there" })
    * def calls =
      """
      ([
        { name: 'admin query list filtered to the domain', method: 'get', path: 'api/v2/admin/sql/monitoring/queries?domain={d}',
          private: { '*': { status: 200, check: emptyList } } },
        { name: "admin query list filtered to the query's id", method: 'get', path: 'api/v2/admin/sql/monitoring/queries?queryId=' + queryId,
          private: { '*': { status: 200, check: emptyList } } },
        { name: "admin query list searched for the query's text", method: 'get', path: 'api/v2/admin/sql/monitoring/queries?sqlText=' + marker,
          private: { '*': { status: 200, check: emptyList } } },
        { name: 'admin query detail', method: 'get', path: 'api/v2/admin/sql/monitoring/queries/' + queryId,
          private: { '*': refused } },
        { name: 'admin query plan', method: 'get', path: 'api/v2/admin/sql/monitoring/queries/' + queryId + '/spark-plan-graph',
          private: { '*': refused } },
        { name: 'admin cancel', method: 'post', path: 'api/v2/admin/sql/monitoring/queries/' + queryId + '/cancel',
          private: { SUPER_ADMIN: refused } }
      ])
      """
    * def asked = personas.filter(p => p.name == 'SUPER_ADMIN' || p.name == 'READ_ONLY_ADMIN')
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(privateDomain)', side: 'private', personas: '#(asked)', calls: '#(calls)' }
