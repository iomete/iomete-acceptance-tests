@lock=api
Feature: Deleted domain, a private one stays hidden from admins, and no domain id comes back

  Deleting a domain leaves its catalogs and secrets behind. A deleted private domain's stay hidden
  from admins, an admin-managed domain's stay visible as before, and neither id can be reused.
  A deleted private domain's catalog and secret can never be removed afterwards, so both
  scenarios run only with IOMETE_ALLOW_PLATFORM_CHANGES. Skips before 4.1.0, and the private
  scenario where private domains are switched off and IOMETE_PRIVATE_DOMAINS_SET_FLAG is not true.

  Not tested here: a deleted private domain's service-account tokens, which the admin token list
  shows again once the domain is gone.

  Background:
    * url baseUrl
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * if (!platformChangesAllowed()) karate.log('IOMETE_ALLOW_PLATFORM_CHANGES is not true, and a deleted domain leaves a catalog and a secret nobody can remove: skipping')
    * if (!platformChangesAllowed()) karate.abort()
    # 4.0.3 had private domains, but not the refusals checked here. Builds from main count as newer
    * if (!platformAtLeast('4.1.0')) karate.log('platform ' + platformVersion + ' predates the private domain refusals, skipping')
    * if (!platformAtLeast('4.1.0')) karate.abort()
    # per attempt: a deleted domain keeps its id reserved, and a retry runs under the same run id
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def secretKey = 'karate-leftover-' + runId
    # from 4.2.0 the refusal says the id was a deleted domain's
    * def reusedMessage = platformAtLeast('4.2.0') ? "This domain id belonged to a deleted domain and can't be used again. Choose a different id." : 'Domain id already exists.'
    * def reused = { status: 400, errorCode: 'BAD_INPUT', errorMessage: '#(reusedMessage)' }
    * def gone = function(d) { return { status: 400, errorCode: 'BAD_INPUT', errorMessage: 'Domain ' + d + ' could not be found.' } }
    Given path 'api/v1/user'
    When method get
    Then status 200
    * def adminUser = response.username

  Scenario: a deleted private domain's catalog and secret stay hidden, and its id is never reused
    The owner creates a catalog and a secret, and the admin deletes the domain. The admin catalog
    list, the catalog and the schema browser still answer as for a missing catalog, the domain's
    secrets and the domain itself are not found, and neither API version creates a domain with its id.

    * def privateDomainsFlag = karate.callSingle('classpath:iomete/helpers/settings/enable-private-domains.feature')
    * if (!privateDomainsFlag.enabled && privateDomainsFlag.flagKnown && java.lang.System.getenv('IOMETE_PRIVATE_DOMAINS_SET_FLAG') == 'true') karate.fail('IOMETE_PRIVATE_DOMAINS_SET_FLAG is true, but private domains are still off: turn on features.privateDomains.enabled in the install values (the rollout flag on older builds)')
    * if (!privateDomainsFlag.enabled) karate.log('private domains cannot be created on this target, skipping')
    * if (!privateDomainsFlag.enabled) karate.abort()

    * def privateDomain = 'karate-priv-' + runId + '-' + suffix
    * def ownerUser = 'karate-priv-owner-' + runId + '-' + suffix
    * def catalogName = 'karate_priv_' + runId + '_' + suffix
    # the domain, if the scenario fails before deleting it, then the owner
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        try {
          // 400 or 404: the scenario deleted it already; anything else may still be the domain
          var res = karate.http(baseUrl + '/api/v1/admin/domains/' + privateDomain).headers(adminHeaders).get();
          if (res.status != 400 && res.status != 404) karate.call('classpath:iomete/helpers/domain/delete-private-domain.feature', { domain: privateDomain }).failed.forEach(f => errors.push(f));
        } catch (e) { errors.push('domain ' + privateDomain + ': ' + e); }
        try { karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: ownerUser }); } catch (e) { errors.push('user ' + ownerUser + ': ' + e); }
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

    * def catalogDir = privateCatalogDir(catalogName)

    * def priv = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(privateDomain)', owner: '#(ownerUser)' }
    * configure headers = priv.ownerHeaders
    Given path 'api/v1/domains', privateDomain, 'spark/settings/catalogs'
    And request { name: '#(catalogName)', lakehouseDir: '#(catalogDir)', catalogType: { type: 'iceberg', subtype: 'rest', classification: 'internal' }, credentials: { accessKey: 'karate-placeholder-access-key', secretKey: 'karate-placeholder-secret-key' } }
    When method post
    Then status 200
    Given path 'api/v2/domains', privateDomain, 'secrets', secretKey
    And request { value: 'karate-leftover' }
    When method put
    Then status 200

    * configure headers = adminHeaders
    Given path 'api/v1/admin/domains', privateDomain
    When method delete
    Then status 204

    # the catalog is missing from every admin catalog view
    Given path 'api/v1/admin/spark/settings/catalogs'
    When method get
    Then status 200
    And match response.items[*].name !contains catalogName
    Given path 'api/v1/admin/spark/settings/catalogs', catalogName
    When method get
    Then status 404
    * def missingCatalog = "Catalog doesn't exist for name: " + catalogName
    And match response == { status: 404, errorCode: 'NOT_FOUND', errorMessage: '#(missingCatalog)' }
    * karate.call('classpath:iomete/helpers/domain/check-domain-access.feature', { domainId: privateDomain, side: 'private', personas: [ { name: 'SUPER_ADMIN', headers: adminHeaders } ], calls: [ { name: 'schema browser', method: 'get', path: 'api/v1/admin/schema/catalogs/' + catalogName + '/namespaces', private: { '*': { status: 404, errorCode: 'NOT_FOUND', message: missingCatalog } } } ] })

    # the domain and its secrets are not found
    Given path 'api/v1/admin/domains', privateDomain
    When method get
    Then status 400
    And match response == gone(privateDomain)
    Given path 'api/v2/domains', privateDomain, 'secrets'
    When method get
    Then status 400
    And match response == gone(privateDomain)

    # the id is never reused, whichever kind of domain asks for it
    Given path 'api/v1/admin/domains'
    And request { id: '#(privateDomain)', name: '#(privateDomain + " again")' }
    When method post
    Then status 400
    And match response == reused
    Given path 'api/v2/admin/domains'
    And request { id: '#(privateDomain)', name: '#(privateDomain + " again")', owner: { id: '#(priv.owner)', type: 'USER' }, isPrivate: true }
    When method post
    Then status 400
    And match response == reused

  Scenario: a deleted admin-managed domain's secret stays visible to admins, and its id is never reused
    An admin saves a secret and deletes the domain. The admin still lists the domain's secret,
    as before private domains, and neither API version creates a domain with its id.

    * if (!adminManagedDomainsAllowed) karate.log('private domains are on without dev mode, so no admin-managed domain can be created, skipping')
    * if (!adminManagedDomainsAllowed) karate.abort()
    * def managedDomain = 'karate-am-' + runId + '-' + suffix
    * def secretPath = 'api/v2/domains/' + managedDomain + '/secrets/' + secretKey
    * configure afterScenario =
      """
      function() {
        var res = karate.http(baseUrl + '/' + secretPath).headers(adminHeaders).delete();
        if (res.status >= 300 && res.status != 404) karate.log('WARNING: the deleted domain ' + managedDomain + ' keeps its secret ' + secretKey + ' (HTTP ' + res.status + ')');
        karate.call('classpath:iomete/helpers/domain/delete-domain.feature', { domain: managedDomain });
      }
      """

    * call read('classpath:iomete/helpers/domain/create-domain.feature') { domainId: '#(managedDomain)' }
    # the admin's domain list is cached, so a domain created a moment ago can answer 403 for a few seconds
    * configure retry = { count: 15, interval: 2000 }
    Given path secretPath
    And request { value: 'karate-leftover' }
    And retry until responseStatus != 403
    When method put
    Then status 200
    Given path 'api/v1/admin/domains', managedDomain
    When method delete
    Then status 204

    Given path 'api/v2/domains', managedDomain, 'secrets'
    When method get
    Then status 200
    And match response[*].key contains secretKey

    Given path 'api/v1/admin/domains'
    And request { id: '#(managedDomain)', name: '#(managedDomain + " again")' }
    When method post
    Then status 400
    And match response == reused
    Given path 'api/v2/admin/domains'
    And request { id: '#(managedDomain)', name: '#(managedDomain + " again")', owner: { id: '#(adminUser)', type: 'USER' }, isPrivate: false }
    When method post
    Then status 400
    And match response == reused
