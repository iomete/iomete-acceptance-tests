@ignore
Feature: Make sure the domain the suite runs in exists and has a namespace.
  Lets the suite run against an environment that was built fresh, where neither exists yet.
  Assigning a namespace also makes the platform create its bundle, which compute creation
  needs. A namespace a private domain holds cannot be shared, so each candidate is tried in
  turn. When the local pool is empty (a planes-only target) one is borrowed
  from a connected data plane instead — the same mechanism resolve-data-planes uses for
  the primary domain. Either way the assignment is shared and never deleted: it is not a
  run fixture, and unassigning would pull it out from under a concurrent run. Call it with:
    karate.callSingle('classpath:iomete/helpers/domain/ensure-domain.feature',
                      { domain: 'karate' })
  Returns:
    domainId  the domain's id

  Scenario: create the domain and give it a namespace, skipping whatever already exists
    * def domainId = domain
    * def usable = function(list){ return list.filter(n => n != 'iomete-system') }

    Given url baseUrl
    And path 'api/v1/admin/domains', domainId
    When method get
    * if (responseStatus == 401 || responseStatus == 403) karate.fail('the admin API refused the token, expected status: 200, actual: ' + responseStatus)
    # a domain that doesn't exist answers 400 BAD_INPUT here, not 404
    Then assert responseStatus == 200 || responseStatus == 400 || responseStatus == 404

    # a named or built-in domain is never created, so a typo cannot leave one behind
    * if (responseStatus != 200 && karate.get('mustExist', false)) karate.fail('domain ' + domainId + ' does not exist and this run does not create it (IOMETE_DOMAIN, or the built-in default domain)')
    * if (responseStatus != 200) karate.call('classpath:iomete/helpers/domain/create-domain.feature', { domainId: domainId })

    # the platform caches a user's domains for a few seconds, so a new domain answers 403 at first
    * configure retry = { count: 12, interval: 5000 }
    Given url baseUrl
    And path 'api/v1/domains', domainId, 'namespaces'
    And retry until responseStatus != 403
    When method get
    Then status 200
    * def assigned = usable(response)
    # already has one, nothing more to do
    * if (assigned.length > 0) karate.abort()

    # a 409 can mean a private domain holds the namespace, so each assign is checked by reading the domain back
    * def hasNamespace = function(){ return karate.call('classpath:iomete/helpers/domain/domain-has-namespace.feature', { domain: domainId }).hasNamespace }
    * def tryEach =
      """
      function(candidates, assign) {
        for (var i = 0; i < candidates.length; i++) {
          assign(candidates[i]);
          if (hasNamespace()) return true;
          karate.log('namespace ' + candidates[i].namespace + ' on data plane ' + candidates[i].dataPlane + ' could not be given to domain ' + domainId + ', trying the next one');
        }
        return false;
      }
      """

    # the local pool first, the everyday path
    Given url baseUrl
    And path 'api/v1/admin/namespaces'
    When method get
    Then status 200
    * def local = usable(response).map(n => ({ namespace: n, dataPlane: 'default' }))
    * def assignLocal = function(c){ karate.call('classpath:iomete/helpers/namespace/assign-local-namespace.feature', { domain: domainId, namespace: c.namespace }) }
    * if (tryEach(local, assignLocal)) karate.abort()
    # a local pool that private domains hold is a broken target, borrowing would move the run to another plane
    * if (local.length > 0) karate.fail('no local namespace can be given to domain ' + domainId + ': tried ' + local.map(c => c.namespace).join(', ') + ' (a private domain may hold them)')

    # empty pool (a planes-only target): borrow a namespace a CONNECTED plane reported, never iomete-system
    Given url baseUrl
    And path 'api/v1/admin/multi-cluster/data-planes'
    When method get
    Then status 200
    * def connected = response.filter(dp => dp.status == 'CONNECTED').map(dp => dp.id)

    Given url baseUrl
    And path 'api/v2/admin/namespaces'
    When method get
    Then status 200
    * def remote = response.filter(n => connected.includes(n.dataPlane) && n.namespace != 'iomete-system')
    * def assignRemote = function(c){ karate.call('classpath:iomete/helpers/namespace/assign-namespace.feature', { domain: domainId, namespace: c.namespace, dataPlane: c.dataPlane }) }
    * if (tryEach(remote, assignRemote)) karate.abort()

    # nothing assignable anywhere is a genuinely broken target, fail loudly
    * karate.fail('no namespace can be given to domain ' + domainId + ': tried ' + remote.map(c => c.namespace + '@' + c.dataPlane).join(', ') + ' (a private domain may hold them)')
