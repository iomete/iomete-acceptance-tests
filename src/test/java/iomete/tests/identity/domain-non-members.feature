@lock=api
Feature: Domain non-members are refused, and members see who owns a private domain

  A user who is not a member of a domain reads none of it, private or admin-managed, and a private
  domain is missing from their domain lists. A member of a private domain sees its private mark,
  and its owners see they own it. Skips before 4.1.0 and where private domains are switched off
  and IOMETE_PRIVATE_DOMAINS_SET_FLAG is not true. The admin-managed half needs an install that
  lets the run create such a domain (adminManagedDomainsAllowed); the private half runs without it.

  Background:
    * url baseUrl
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    # 4.0.3 had private domains, but not the refusals checked here. Builds from main count as newer
    * if (!platformAtLeast('4.1.0')) karate.log('platform ' + platformVersion + ' predates the private domain refusals, skipping')
    * if (!platformAtLeast('4.1.0')) karate.abort()
    * def privateDomainsFlag = karate.callSingle('classpath:iomete/helpers/settings/enable-private-domains.feature')
    * if (!privateDomainsFlag.enabled && privateDomainsFlag.flagKnown && java.lang.System.getenv('IOMETE_PRIVATE_DOMAINS_SET_FLAG') == 'true') karate.fail('IOMETE_PRIVATE_DOMAINS_SET_FLAG is true, but private domains are still off: turn on features.privateDomains.enabled in the install values (the rollout flag on older builds)')
    * if (!privateDomainsFlag.enabled) karate.log('private domains cannot be created on this target, skipping')
    * if (!privateDomainsFlag.enabled) karate.abort()

    # per attempt: a deleted domain keeps its id reserved, and a retry runs under the same run id
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def privateDomain = 'karate-priv-' + runId + '-' + suffix
    * def managedDomain = 'karate-am-' + runId + '-' + suffix
    * def ownerUser = 'karate-priv-owner-' + runId + '-' + suffix
    * def memberUser = 'karate-priv-member-' + runId + '-' + suffix
    * def plainUser = 'karate-priv-plain-' + runId + '-' + suffix

    # teardown: the private domain with its users (delete-private-domain.feature), then the
    # admin-managed domain. Every step runs, and one failure fails the run
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        try {
          karate.call('classpath:iomete/helpers/domain/delete-private-domain.feature', { domain: privateDomain }).failed.forEach(f => errors.push(f));
        } catch (e) { errors.push('domain ' + privateDomain + ': ' + e); }
        try {
          karate.call('classpath:iomete/helpers/domain/delete-domain.feature', { domain: managedDomain }).failed.forEach(f => errors.push(f));
        } catch (e) { errors.push('domain ' + managedDomain + ': ' + e); }
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

    * def priv = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(privateDomain)', owner: '#(ownerUser)' }
    * def ownerHeaders = priv.ownerHeaders
    * if (adminManagedDomainsAllowed) karate.call('classpath:iomete/helpers/domain/create-domain.feature', { domainId: managedDomain })
    # signed in with a new user's temporary password, so each is created afresh
    * def signIn =
      """
      function(username) {
        karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: username });
        var created = karate.call('classpath:iomete/helpers/user/create-user.feature', { username: username });
        var login = karate.call('classpath:iomete/helpers/user/login.feature', { username: created.username, password: created.temporaryPassword });
        return { name: 'NON_MEMBER', username: created.username, headers: { Authorization: 'Bearer ' + login.accessToken } };
      }
      """
    * def plain = signIn(plainUser)

  Scenario: a non-member is refused on a private and on an admin-managed domain
    A private domain answers its non-members as if it did not exist where iom-identity serves the
    domain, and refuses them elsewhere. An admin-managed domain still shows itself and a member's
    roles to anyone, and refuses the rest.

    * def notFound = { status: 400, errorCode: 'BAD_INPUT', message: 'Domain {d} could not be found.' }
    # a private domain hides itself from non-members; the other refusals are checked by status and code
    * def noAccess = { status: 403, errorCode: 'FORBIDDEN' }
    * def noPermission = { status: 403, errorCode: 'FORBIDDEN' }
    * def adminsOnly = { status: 403, errorCode: 'FORBIDDEN' }
    * def calls =
      """
      ([
        { name: 'domain', method: 'get', path: 'api/v1/domains/{d}',
          private: { '*': notFound }, managed: { '*': 200 } },
        { name: "a user's roles", method: 'get', path: 'api/v1/domains/{d}/members/USER/' + ownerUser + '/roles',
          private: { '*': notFound }, managed: { '*': 200 } },
        { name: 'members', method: 'get', path: 'api/v1/domains/{d}/members',
          private: { '*': noAccess }, managed: { '*': noAccess } },
        { name: 'roles', method: 'get', path: 'api/v1/domains/{d}/roles',
          private: { '*': noAccess }, managed: { '*': noAccess } },
        { name: 'Spark jobs', method: 'get', path: 'api/v1/domains/{d}/spark/jobs',
          private: { '*': noPermission } },
        { name: 'Spark jobs, admin-managed', method: 'get', path: 'api/v1/domains/{d}/spark/jobs',
          managed: { '*': noPermission } },
        { name: 'secrets', method: 'get', path: 'api/v2/domains/{d}/secrets',
          private: { '*': noPermission } },
        { name: 'secrets, admin-managed', method: 'get', path: 'api/v2/domains/{d}/secrets',
          managed: { '*': noPermission } },
        { name: 'create a role', method: 'post', path: 'api/v1/domains/{d}/roles', body: { name: 'karate-non-member', permissions: [] },
          private: { '*': noPermission } },
        { name: 'create a role, admin-managed', method: 'post', path: 'api/v1/domains/{d}/roles', body: { name: 'karate-non-member', permissions: [] },
          managed: { '*': noPermission } },
        { name: 'add a member', method: 'post', path: 'api/v1/domains/{d}/members', body: [ { type: 'USER', value: plainUser } ],
          private: { '*': noPermission } },
        { name: 'add a member, admin-managed', method: 'post', path: 'api/v1/domains/{d}/members', body: [ { type: 'USER', value: plainUser } ],
          managed: { '*': 403 } },
        { name: "catalogs given to the domain", method: 'get', path: 'api/v1/admin/spark/settings/catalogs/domain/{d}/permissions',
          private: { '*': adminsOnly }, managed: { '*': adminsOnly } }
      ])
      """
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(privateDomain)', side: 'private', personas: '#([plain])', calls: '#(calls)' }
    * if (adminManagedDomainsAllowed) karate.call('classpath:iomete/helpers/domain/check-domain-access.feature', { domainId: managedDomain, side: 'managed', personas: [plain], calls: calls })

  Scenario: a private domain is missing from a non-member's domain lists
    Both lists, the user's and the admin route any signed-in user may call, keep the admin-managed
    domain and leave the private one out.

    * configure headers = plain.headers
    Given path 'api/v1/domains'
    When method get
    Then status 200
    * def ids = response.map(d => d.id)
    * assert !adminManagedDomainsAllowed || ids.includes(managedDomain)
    * match ids !contains privateDomain

    Given path 'api/v1/admin/domains'
    When method get
    Then status 200
    * def ids = response.map(d => d.id)
    * assert !adminManagedDomainsAllowed || ids.includes(managedDomain)
    * match ids !contains privateDomain

  Scenario: a non-member gets no default role in an admin-managed domain
    From 4.1.0 a domain's default role counts only for its members, so the roles an admin reads
    for a non-member are none, where before they were the default role. This changes what users
    outside an admin-managed domain could do there.

    * if (!adminManagedDomainsAllowed) karate.log('private domains are on without dev mode, so no admin-managed domain can be created, skipping')
    * if (!adminManagedDomainsAllowed) karate.abort()
    * configure headers = adminHeaders
    # the admin's domain list is cached, so a domain created a moment ago can answer 403 for a few seconds
    * configure retry = { count: 15, interval: 2000 }
    Given path 'api/v1/domains', managedDomain, 'members/USER', plain.username, 'roles'
    And retry until responseStatus != 403
    When method get
    Then status 200
    And match response == []

    * configure headers = plain.headers
    Given path 'api/v1/domains', managedDomain, 'spark/jobs'
    When method get
    Then status 403

  Scenario: a private domain's members see its private mark, and every owner sees they own it
    The owner makes a member a second owner and adds the non-member as a plain member. The user
    endpoint shows each of them the domain as private, and as theirs only to the two owners.

    * def coOwner = signIn(memberUser)
    * configure headers = ownerHeaders
    Given path 'api/v1/domains', privateDomain, 'members'
    And request [ { type: 'USER', value: '#(plain.username)' } ]
    When method post
    Then status 204
    Given path 'api/v1/domains', privateDomain, 'owners'
    And request { username: '#(coOwner.username)' }
    When method post
    Then status 200

    * def domainAs =
      """
      function(headers) {
        // a user's domains are cached for a few seconds
        for (var i = 0; i < 15; i++) {
          var res = karate.http(baseUrl + '/api/v2/user').headers(headers).get();
          if (res.status != 200) karate.fail('GET api/v2/user answered ' + res.status + ': ' + karate.toString(res.body));
          var found = res.body.domains.find(d => d.id == privateDomain);
          if (found) return found;
          java.lang.Thread.sleep(2000);
        }
        return null;
      }
      """
    * def asOwner = domainAs(ownerHeaders)
    * def asCoOwner = domainAs(coOwner.headers)
    * def asMember = domainAs(plain.headers)
    * url baseUrl
    * match asOwner contains { isPrivate: true, isOwner: true }
    * match asCoOwner contains { isPrivate: true, isOwner: true }
    * match asMember contains { isPrivate: true, isOwner: false }
