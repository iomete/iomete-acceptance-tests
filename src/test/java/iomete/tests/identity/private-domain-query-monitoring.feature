@lock=namespace,spark
Feature: Private domain queries, missing from admin query monitoring

  A query run in a private domain is its owners' alone: no admin finds it in query monitoring,
  reads its SQL text or plan, or cancels it. Needs a namespace no domain holds (the all-in-one's
  `spark-private`), and skips without one unless IOMETE_REQUIRE_FREE_NAMESPACE is true. It takes
  `namespace` with `spark`, since the private domain namespace feature takes the same free namespace.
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
    # ends in `n`, so a feature in the `api` lane that starts in the same millisecond gets another name
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36) + 'n'
    * def privateDomain = 'karate-priv-' + runId + '-' + suffix
    * def ownerUser = 'karate-priv-owner-' + runId + '-' + suffix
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

    # the owner's compute, in a namespace no domain holds
    * def started = call read('classpath:iomete/helpers/domain/start-private-domain-compute.feature') { privateDomain: '#(privateDomain)', ownerHeaders: '#(ownerHeaders)', computeName: '#(computeName)', description: 'managed by iomete/tests/identity/private-domain-query-monitoring.feature' }
    * if (!started.namespace) karate.log('no namespace on the local plane is free for a private domain, skipping')
    * if (!started.namespace) karate.abort()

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
