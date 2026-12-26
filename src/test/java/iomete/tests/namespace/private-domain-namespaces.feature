@lock=namespace
Feature: Private domain namespaces, held by one domain and kept while in use

  A private domain cannot take a namespace another domain holds, nor the data plane's release
  namespace. A namespace no domain holds it takes alone: no other domain can share it, and the
  admin cannot take it away while the domain still has a job defined there.

  Private domains arrived in 4.0.3 and can only be created where the install turns them on (or,
  on 4.0.3, the `privateDomains` rollout flag, which IOMETE_PRIVATE_DOMAINS_SET_FLAG lets the
  suite turn on), so every scenario skips on older platforms and where they cannot be created.

  Background:
    * url baseUrl
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    # private domains arrived in 4.0.3. Builds from main count as newer
    * if (!platformAtLeast('4.0.3')) karate.log('platform ' + platformVersion + ' predates private domains, skipping')
    * if (!platformAtLeast('4.0.3')) karate.abort()
    * def privateDomainsFlag = karate.callSingle('classpath:iomete/helpers/settings/enable-private-domains.feature')
    * if (!privateDomainsFlag.enabled && privateDomainsFlag.flagKnown && java.lang.System.getenv('IOMETE_PRIVATE_DOMAINS_SET_FLAG') == 'true') karate.fail('IOMETE_PRIVATE_DOMAINS_SET_FLAG is true, but the privateDomains rollout flag could not be turned on')
    * if (!privateDomainsFlag.enabled) karate.log('private domains cannot be created on this target, skipping')
    * if (!privateDomainsFlag.enabled) karate.abort()

    # iom-cluster lists the namespaces of its Helm values, then its own release namespace last
    Given path 'api/v1/admin/namespaces'
    When method get
    Then status 200
    * def releaseNamespace = response[response.length - 1]
    * def isRelease = function(n) { return n.namespace == releaseNamespace && (n.dataPlane || 'default') == 'default' }

    # per attempt: a deleted domain keeps its id reserved, and a retry runs under the same run id
    # ends in `n`, so a feature in the `api` lane that starts in the same millisecond gets another name
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36) + 'n'
    * def privateDomain = 'karate-priv-' + runId + '-' + suffix
    * def ownerUser = 'karate-priv-owner-' + runId + '-' + suffix
    # cleanup-run-domain sweeps a cancelled run's karate-ns-<run id>-* domains
    * def adminDomain = 'karate-ns-' + runId + '-' + suffix
    # what a scenario made, every assignment included (a wrongly accepted one too), removed in reverse
    * def made = { jobId: null, ownerHeaders: null, assigned: [], adminDomain: false }
    * def recordAssigned = function(domainId, namespace, dataPlane) { made.assigned.push({ domain: domainId, namespace: namespace, dataPlane: dataPlane }) }
    * def conflict = function(message) { return { errorMessage: message, errorCode: 'CONFLICT', status: 409 } }
    * configure afterScenario =
      """
      function() {
        // the scenario may end signed in as the owner, and the rest is the admin's call
        karate.configure('headers', adminHeaders);
        var errors = [];
        var step = function(label, fn) { try { fn(); return true; } catch (e) { errors.push(label + ': ' + e); return false; } };
        // the platform counts a job definition as use, and refuses to release its namespace until it is gone
        step('job', function() {
          if (!made.jobId) return;
          var res = karate.http(baseUrl + '/api/v1/domains/' + privateDomain + '/spark/jobs/' + made.jobId).headers(made.ownerHeaders).delete();
          if (res.status >= 300 && res.status != 404) throw 'HTTP ' + res.status;
        });
        // every namespace before its domain: a deleted private domain keeps one it still holds closed to every domain
        var holding = {};
        var toRelease = made.assigned.slice();
        // what each domain holds by its own listing too, since an assign that timed out may still have landed
        var addListed = function(domainId, headers) {
          var listed = step('namespaces of domain ' + domainId, function() {
            // a user's domains are cached for a few seconds, so the lister can still be refused at first
            var res;
            for (var i = 0; i < 15; i++) {
              res = karate.http(baseUrl + '/api/v3/domains/' + domainId + '/namespaces').headers(headers).get();
              if (res.status != 403) break;
              java.lang.Thread.sleep(2000);
            }
            if (res.status != 200) throw 'listing answered HTTP ' + res.status;
            res.body.forEach(function(n) {
              var plane = n.dataPlane || 'default';
              if (!toRelease.some(function(a) { return a.domain == domainId && a.namespace == n.namespace && a.dataPlane == plane; })) toRelease.push({ domain: domainId, namespace: n.namespace, dataPlane: plane });
            });
          });
          if (!listed) holding[domainId] = true;
        };
        if (made.ownerHeaders) addListed(privateDomain, made.ownerHeaders);
        if (made.adminDomain) addListed(adminDomain, adminHeaders);
        toRelease.forEach(function(a) {
          var released = step('namespace ' + a.namespace + ' of domain ' + a.domain, function() {
            var res = karate.http(baseUrl + '/api/v2/domains/' + a.domain + '/namespaces/' + a.namespace + '?dataPlane=' + a.dataPlane).headers(adminHeaders).delete();
            var body = karate.toString(res.body);
            // a mapping already gone answers 403 "not allowed in domain"
            if (res.status != 200 && res.status != 404 && !(res.status == 403 && body.indexOf('is not allowed in domain') >= 0)) throw 'HTTP ' + res.status + ' ' + body;
          });
          if (!released) holding[a.domain] = true;
        });
        if (holding[privateDomain]) errors.push('domain ' + privateDomain + ': kept, since it still holds a namespace. Release the namespace, then delete it');
        else step('domain ' + privateDomain, function() {
          var res = karate.http(baseUrl + '/api/v1/admin/domains/' + privateDomain).headers(adminHeaders).delete();
          if (res.status != 204 && res.status != 400 && res.status != 404) throw 'HTTP ' + res.status;
        });
        if (made.adminDomain && holding[adminDomain]) errors.push('domain ' + adminDomain + ': kept, since it still holds a namespace. Release the namespace, then delete it');
        else if (made.adminDomain) step('domain ' + adminDomain, function() {
          var r = karate.call('classpath:iomete/helpers/domain/delete-domain.feature', { domain: adminDomain });
          if (r.failed.length > 0) throw r.failed.join(', ');
        });
        step('user ' + ownerUser, function() { karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: ownerUser }); });
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

  Scenario: a private domain cannot take a namespace another domain holds
    Asks for a namespace the run's domain holds. The release namespace is refused before the
    holder is checked, so it cannot show this rule. Where the run's domain holds only the release
    namespace (a peer), the scenario skips.

    # decided before anything is made, so a peer skips at once
    Given path 'api/v3/domains', domain, 'namespaces'
    When method get
    Then status 200
    * def held = response.find(n => (n.dataPlane || 'default') == 'default' && !isRelease(n))
    * if (!held) karate.log('the run\'s domain holds no local namespace but the release namespace ' + releaseNamespace + ', so none can show the rule, skipping')
    * if (!held) karate.abort()
    * def heldPlane = 'default'

    * def priv = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(privateDomain)', owner: '#(ownerUser)' }
    * eval made.ownerHeaders = priv.ownerHeaders
    * configure headers = adminHeaders

    Given path 'api/v3/domains', privateDomain, 'namespaces'
    And request { namespace: '#(held.namespace)', dataPlane: '#(heldPlane)' }
    When method post
    * if (responseStatus == 200) recordAssigned(privateDomain, held.namespace, heldPlane)
    Then status 409
    And match response == conflict('Domain ' + privateDomain + ' is private and cannot share namespaces, but namespace ' + held.namespace + ' on data plane ' + heldPlane + ' is already assigned to another domain.')

  Scenario: a private domain never gets the release namespace
    The release namespace holds the platform's own secrets. The refusal arrived after 4.0.3, so
    the scenario skips below 4.1.0, the next planned release; builds from main run it.

    * if (!platformAtLeast('4.1.0')) karate.log('platform ' + platformVersion + ' predates the release namespace refusal, skipping')
    * if (!platformAtLeast('4.1.0')) karate.abort()
    * def priv = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(privateDomain)', owner: '#(ownerUser)' }
    * eval made.ownerHeaders = priv.ownerHeaders
    * configure headers = adminHeaders

    Given path 'api/v3/domains', privateDomain, 'namespaces'
    And request { namespace: '#(releaseNamespace)', dataPlane: 'default' }
    When method post
    * if (responseStatus == 200) recordAssigned(privateDomain, releaseNamespace, 'default')
    Then status 400
    * def refusal = 'Namespace ' + releaseNamespace + " is the platform's release namespace and cannot be assigned to private domain " + privateDomain + '.'
    And match response == { errorMessage: '#(refusal)', errorCode: 'BAD_INPUT', status: 400 }

  Scenario: an admin-managed domain still gets the release namespace
    The refusal above is for private domains only.

    * if (!platformAtLeast('4.1.0')) karate.log('platform ' + platformVersion + ' predates the release namespace refusal, skipping')
    * if (!platformAtLeast('4.1.0')) karate.abort()
    * if (!adminManagedDomainsAllowed) karate.log('private domains are on without dev mode, so no admin-managed domain can be created, skipping')
    * if (!adminManagedDomainsAllowed) karate.abort()
    * eval made.adminDomain = true
    * def adminCreated = call read('classpath:iomete/helpers/domain/create-domain.feature') { domainId: '#(adminDomain)', owner: null }

    Given path 'api/v3/domains', adminDomain, 'namespaces'
    And request { namespace: '#(releaseNamespace)', dataPlane: 'default' }
    When method post
    * if (responseStatus == 200) recordAssigned(adminDomain, releaseNamespace, 'default')
    Then status 200

  Scenario: a private domain takes a free namespace alone, and keeps it while a job is defined there
    Needs a namespace no domain holds on the local plane; it skips where there is none, unless
    IOMETE_REQUIRE_FREE_NAMESPACE is true (the all-in-one, which lists one). The job is never
    run, since the platform counts a job definition as use.

    * def priv = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(privateDomain)', owner: '#(ownerUser)' }
    * def ownerHeaders = priv.ownerHeaders
    * eval made.ownerHeaders = ownerHeaders
    * configure headers = adminHeaders

    # what the private domain may take: not held by any domain, and on 4.0.3 never the release namespace,
    # which that version still offered
    Given path 'api/v2/admin/namespaces'
    And param assignableTo = privateDomain
    When method get
    Then status 200
    * def free = response.filter(n => n.dataPlane == 'default' && !isRelease(n))
    * def requireFree = java.lang.System.getenv('IOMETE_REQUIRE_FREE_NAMESPACE') == 'true'
    * if (free.length == 0 && requireFree) karate.fail('IOMETE_REQUIRE_FREE_NAMESPACE is true, but no namespace on the local plane is free for a private domain')
    * if (free.length == 0) karate.log('no namespace on the local plane is free for a private domain, skipping')
    * if (free.length == 0) karate.abort()

    # an overlapping run can take a free namespace between the listing and the assign, so try the next one then
    * def takeFirst =
      """
      function(list) {
        for (var i = 0; i < list.length; i++) {
          var res = karate.http(baseUrl + '/api/v3/domains/' + privateDomain + '/namespaces').headers(adminHeaders).post({ namespace: list[i].namespace, dataPlane: 'default' });
          if (res.status == 200) { recordAssigned(privateDomain, list[i].namespace, 'default'); return list[i].namespace; }
          if (res.status != 409) karate.fail('assigning free namespace ' + list[i].namespace + ' answered ' + res.status + ' ' + karate.toString(res.body));
        }
        return null;
      }
      """
    * def namespace = takeFirst(free)
    * url baseUrl
    * if (!namespace && requireFree) karate.fail('IOMETE_REQUIRE_FREE_NAMESPACE is true, but overlapping runs took every free namespace first')
    * if (!namespace) karate.log('overlapping runs took every free namespace first, skipping')
    * if (!namespace) karate.abort()

    # held once, and by no other domain
    Given path 'api/v3/domains', privateDomain, 'namespaces'
    And request { namespace: '#(namespace)', dataPlane: 'default' }
    When method post
    Then status 409
    And match response == conflict('Resource conflict error!')

    # no other domain can share it, checked where the run can create one
    * def shareWithAdminDomain =
      """
      function() {
        made.adminDomain = true;
        karate.call('classpath:iomete/helpers/domain/create-domain.feature', { domainId: adminDomain, owner: null });
        var res = karate.http(baseUrl + '/api/v3/domains/' + adminDomain + '/namespaces').headers(adminHeaders).post({ namespace: namespace, dataPlane: 'default' });
        if (res.status == 200) recordAssigned(adminDomain, namespace, 'default');
        return res.body;
      }
      """
    * def sharingRefusal = conflict('Namespace ' + namespace + ' on data plane default belongs to a private domain and cannot be shared with domain ' + adminDomain + '.')
    * def shared = adminManagedDomainsAllowed ? shareWithAdminDomain() : sharingRefusal
    * url baseUrl
    * match shared == sharingRefusal

    # the owner defines a job there and never runs it
    * def picked = call read('classpath:iomete/helpers/compute/pick-node-types.feature') { preferredDriver: 'karate-xs', preferredExecutor: 'karate-xs' }
    * configure headers = ownerHeaders
    Given path 'api/v1/user'
    When method get
    Then status 200
    * def ownerId = response.id
    * configure retry = { count: 15, interval: 2000 }
    Given path 'api/v1/bundles'
    And params { scope: 'OWNED', domain: '#(privateDomain)' }
    And retry until responseStatus != 200 || response.items.length > 0
    When method get
    Then status 200
    * def bundle = response.items[0]
    * match bundle == '#notnull'
    * def jobName = 'karate-priv-job-' + runId + '-' + suffix
    * def jobRequest =
      """
      {
        name: '#(jobName)',
        namespace: '#(namespace)',
        description: 'never run, managed by iomete/tests/namespace/private-domain-namespaces.feature',
        jobType: 'MANUAL',
        jobUser: '#(ownerId)',
        bundleId: '#(bundle.bundleId)',
        template: {
          image: '#(sparkImage)',
          mainApplicationFile: 'local:///opt/spark/examples/src/main/python/pi.py',
          applicationType: 'python',
          arguments: ['2'],
          restartPolicy: { type: 'Never' },
          instanceConfig: { driverType: '#(picked.driverNodeType)', executorType: '#(picked.executorNodeType)', executorCount: 1, singleNodeDeployment: false },
          maxExecutionDurationSeconds: '1800'
        }
      }
      """
    # namespace grants reach iom-cluster through a cache, so the first create may be refused the new namespace
    Given path 'api/v1/domains', privateDomain, 'spark/jobs'
    And request jobRequest
    And retry until responseStatus != 403
    When method post
    * if (responseStatus != 200 && responseStatus != 201) karate.fail('creating the job answered ' + responseStatus + ': ' + karate.toString(response))
    Given path 'api/v1/domains', privateDomain, 'spark/jobs'
    When method get
    Then status 200
    * def job = response.find(j => j.name == jobName)
    * match job == '#notnull'
    * eval made.jobId = job.id

    # the admin cannot take the namespace away while the job is defined there
    * configure headers = adminHeaders
    Given path 'api/v2/domains', privateDomain, 'namespaces', namespace
    And param dataPlane = 'default'
    When method delete
    Then status 409
    And match response == conflict('Namespace ' + namespace + ' on data plane default is still used by private domain ' + privateDomain + '. Its owners must remove or move them first (Spark jobs: 1).')

    # once the owner deletes the job, it can
    * configure headers = ownerHeaders
    Given path 'api/v1/domains', privateDomain, 'spark/jobs', job.id
    When method delete
    Then assert responseStatus == 200 || responseStatus == 204
    * eval made.jobId = null

    * configure headers = adminHeaders
    Given path 'api/v2/domains', privateDomain, 'namespaces', namespace
    And param dataPlane = 'default'
    When method delete
    Then status 200
    * eval made.assigned = made.assigned.filter(a => !(a.domain == privateDomain && a.namespace == namespace))

    # released for real: another domain, the run's own, may take it again
    Given path 'api/v2/admin/namespaces'
    And param assignableTo = domain
    When method get
    Then status 200
    And match response contains { namespace: '#(namespace)', dataPlane: 'default' }
