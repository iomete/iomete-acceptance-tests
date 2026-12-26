@lock=api
Feature: Private domain, no admin gets in

  No platform admin, the super admin included, reads or changes a private domain's data. The
  domain's own endpoints are checked as every admin role; each other area as the super admin and
  the roles that own it. The same calls on an admin-managed domain are in
  `admin-managed-domain-admin-access.feature`. Skips before 4.1.0, the first release with these
  refusals, and where private domains are switched off and IOMETE_PRIVATE_DOMAINS_SET_FLAG is not
  true.

  Not tested here: the admin token list, which the public gateway does not route, and an admin
  changing a member's email through the user API, which is still open.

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

    * def personas = karate.callSingle('classpath:iomete/helpers/user/admin-personas.feature').personas
    * def persona = function(name) { return personas.find(p => p.name == name) }
    * def only = function(names) { return personas.filter(p => names.indexOf(p.name) >= 0) }

    # per attempt: a deleted domain keeps its id reserved, and a retry runs under the same run id
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def privateDomain = 'karate-priv-' + runId + '-' + suffix
    * def ownerUser = 'karate-priv-owner-' + runId + '-' + suffix
    * def memberUser = 'karate-priv-member-' + runId + '-' + suffix
    * def idpUser = 'karate-priv-idp-' + runId + '-' + suffix
    * def plainUser = 'karate-priv-plain-' + runId + '-' + suffix
    * def groupName = 'karate-priv-group-' + runId + '-' + suffix
    * def made = { dmMember: false }

    # teardown: the domain's catalogs as its owner, then the domain and the users
    # (delete-private-domain.feature), then the group. Every step runs, and one failure fails the run
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        try {
          var swept = karate.call('classpath:iomete/helpers/domain/delete-private-domain.feature', { domain: privateDomain });
          swept.failed.forEach(f => errors.push(f));
        } catch (e) { errors.push('domain ' + privateDomain + ': ' + e); }
        var res = karate.http(baseUrl + '/api/v1/admin/identity/groups/' + groupName).headers(adminHeaders).delete();
        if (res.status >= 300 && res.status != 404) errors.push('group ' + groupName + ': HTTP ' + res.status);
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

    * def priv = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(privateDomain)', owner: '#(ownerUser)' }
    * def ownerHeaders = priv.ownerHeaders
    # created afresh, since only a new user comes with a password
    * def freshUser = function(username) { karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: username }); return karate.call('classpath:iomete/helpers/user/create-user.feature', { username: username }) }
    * def member = freshUser(memberUser)
    * def plain = freshUser(plainUser)
    * configure headers = ownerHeaders
    Given path 'api/v1/domains', privateDomain, 'members'
    And request [ { type: 'USER', value: '#(member.username)' } ]
    When method post
    Then status 204
    * configure headers = adminHeaders

  Scenario: every admin is refused on a private domain's own endpoints
    Reads and changes of the domain, its members, roles, catalogs, owners, Spark jobs and
    applications, secrets and data catalog search. Changes send real bodies, so a call that got
    through would show as a success rather than a refusal.

    Given path 'api/v2/domains', domain, 'data-catalog/enabled'
    When method get
    # 204 answers, 501 has no search backend; anything else is a fault, not a reason to skip search
    * if (responseStatus != 204 && responseStatus != 501) karate.fail('data-catalog/enabled answered ' + responseStatus + ', expected 204 or 501')
    * def searchEnabled = responseStatus == 204
    * def calls = read('classpath:iomete/helpers/domain/domain-access-calls.js')({ member: member.username, plain: plain.username, searchEnabled: searchEnabled })
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(privateDomain)', side: 'private', personas: '#(personas)', calls: '#(calls)' }

  Scenario: admins see a private domain's users read-only, and never its groups
    Admins may list a private domain's users, but not its groups, and only its owners add or
    remove members. Asked as the super admin, a domain manager and the Read-Only Admin.

    Given path 'api/v1/admin/identity/groups'
    And request { name: '#(groupName)' }
    When method post
    Then status 201
    * configure headers = ownerHeaders
    Given path 'api/v1/domains', privateDomain, 'members'
    And request [ { type: 'GROUP', value: '#(groupName)' } ]
    When method post
    Then status 204
    Given path 'api/v1/domains', privateDomain, 'members'
    When method get
    Then status 200
    * def membership = (response.items || response).find(m => m.identity.value == member.username)
    * match membership == '#notnull'
    * configure headers = adminHeaders

    * def onlyUsers = function(b) { return b.items.length > 0 && b.items.every(m => m.identity.type == 'USER') && b.items.some(m => m.identity.value == member.username) }
    * def noGroups = function(b) { return b.items.length == 0 && b.total == 0 }
    * def ownersOnly = { status: 403, errorCode: 'ACCESS_DENIED', message: 'Only the owners of a private domain can change its members' }
    * def needsDomainManager = { status: 403, errorCode: 'FORBIDDEN' }
    * def calls =
      """
      ([
        { name: 'admin member list', method: 'get', path: 'api/v1/admin/domains/{d}/members',
          private: { '*': { status: 200, check: onlyUsers } } },
        { name: 'admin group list', method: 'get', path: 'api/v1/admin/domains/{d}/members?type=GROUP',
          private: { '*': { status: 200, check: noGroups } } },
        { name: 'admin removes a member', method: 'delete', path: 'api/v1/admin/domains/{d}/members/' + membership.id,
          private: { SUPER_ADMIN: ownersOnly, DOMAIN_MANAGER: ownersOnly, '*': needsDomainManager } }
      ])
      """
    * def asked = only(['SUPER_ADMIN', 'DOMAIN_MANAGER', 'READ_ONLY_ADMIN'])
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(privateDomain)', side: 'private', personas: '#(asked)', calls: '#(calls)' }

  Scenario: no admin can take over the account of a private domain's member
    Resetting a member's password and changing their email through SCIM are refused, so an admin
    cannot sign in as them. SCIM changes only the emails of users it created, so it is asked about a
    member made through SCIM, and answers in its own error shape. The email reads back unchanged.
    Asked as the super admin and an IAM manager.

    * def idp = call read('classpath:iomete/helpers/user/create-scim-user.feature') { username: '#(idpUser)' }
    * configure headers = ownerHeaders
    Given path 'api/v1/domains', privateDomain, 'members'
    And request [ { type: 'USER', value: '#(idp.username)' } ]
    When method post
    Then status 204
    * configure headers = adminHeaders

    * def username = member.username
    * def denial = function(u) { return 'User ' + u + ' belongs to a private domain, so an admin cannot change how they sign in' }
    * def refused = ({ status: 403, errorCode: 'ACCESS_DENIED', message: denial(username) })
    * def isScimError = function(b) { return b.status == '403' && b.schemas[0] == 'urn:ietf:params:scim:api:messages:2.0:Error' }
    * def scimRefused = ({ status: 403, message: denial(idp.username), check: isScimError })
    * def needsIam = { status: 403, errorCode: 'FORBIDDEN' }
    * def scimHeaders = { 'Content-Type': 'application/scim+json' }
    * def password = 'Karate-' + java.util.UUID.randomUUID() + '!1'
    * def newEmail = 'karate-taken-' + runId + '-' + suffix + '@iomete.test'
    * def scimUser = ({ schemas: ['urn:ietf:params:scim:schemas:core:2.0:User'], userName: idp.username, name: { givenName: idp.username, familyName: 'test-user' }, emails: [ { value: newEmail, primary: true } ] })
    * def scimPatch = ({ schemas: ['urn:ietf:params:scim:api:messages:2.0:PatchOp'], Operations: [ { op: 'replace', path: 'emails', value: [ { value: newEmail, primary: true } ] } ] })
    * def calls =
      """
      ([
        { name: 'reset password', method: 'patch', path: 'api/v1/admin/identity/users/' + username + '/reset-password',
          body: { newPassword: password, confirmPassword: password, temporary: false },
          private: { SUPER_ADMIN: refused, IAM_MANAGER: refused, '*': needsIam } },
        { name: 'SCIM replace', method: 'put', path: 'api/v1/admin/identity/scim/v2/Users/' + idp.username,
          body: scimUser, headers: scimHeaders, private: { SUPER_ADMIN: scimRefused, IAM_MANAGER: scimRefused } },
        { name: 'SCIM patch', method: 'patch', path: 'api/v1/admin/identity/scim/v2/Users/' + idp.username,
          body: scimPatch, headers: scimHeaders, private: { SUPER_ADMIN: scimRefused, IAM_MANAGER: scimRefused } }
      ])
      """
    * def asked = only(['SUPER_ADMIN', 'IAM_MANAGER', 'READ_ONLY_ADMIN'])
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(privateDomain)', side: 'private', personas: '#(asked)', calls: '#(calls)' }

    Given path 'api/v1/admin/identity/users', idp.username
    When method get
    Then status 200
    And match response.item.email == idp.user.email

  Scenario: a private domain's catalog is missing from the admin's schema browser and table maintenance
    The owner creates a catalog. Schema browsing through iom-cluster and iom-sql, and table
    maintenance, answer as for a catalog that does not exist. Asked as the super admin, a Spark
    catalog manager and the Read-Only Admin. Placeholder keys are enough: neither check reaches
    storage.

    * def catalogName = 'karate_priv_' + runId + '_' + suffix
    * def catalogDir = privateCatalogDir(catalogName)
    * configure headers = ownerHeaders
    Given path 'api/v1/domains', privateDomain, 'spark/settings/catalogs'
    And request { name: '#(catalogName)', lakehouseDir: '#(catalogDir)', catalogType: { type: 'iceberg', subtype: 'rest', classification: 'internal' }, credentials: { accessKey: 'karate-placeholder-access-key', secretKey: 'karate-placeholder-secret-key' } }
    When method post
    Then status 200
    * configure headers = adminHeaders

    * def missing = ({ status: 404, errorCode: 'NOT_FOUND', message: "Catalog doesn't exist for name: " + catalogName })
    * def maintenanceMissing = ({ status: 404, errorCode: 'NOT_FOUND', message: "Catalog '" + catalogName + "' not found or not accessible" })
    * def needsCatalogManager = { status: 403, errorCode: 'FORBIDDEN' }
    * def calls =
      """
      ([
        { name: 'schema browser', method: 'get', path: 'api/v1/admin/schema/catalogs/' + catalogName + '/namespaces',
          private: { '*': missing } },
        { name: 'SQL schema browser', method: 'get', path: 'api/v2/admin/sql/schema/catalogs/' + catalogName + '/namespaces',
          private: { '*': missing } },
        { name: 'table maintenance', method: 'get', path: 'api/v1/admin/compaction/catalogs/' + catalogName + '/config',
          private: { SUPER_ADMIN: maintenanceMissing, SPARK_CATALOG_MANAGER: maintenanceMissing, READ_ONLY_ADMIN: maintenanceMissing, '*': needsCatalogManager } }
      ])
      """
    * def asked = only(['SUPER_ADMIN', 'SPARK_CATALOG_MANAGER', 'READ_ONLY_ADMIN', 'IAM_MANAGER'])
    # iom-sql's schema routes answer 409 while the arrowFlightForDbExplorer flag is off
    * if (!arrowFlightDbExplorerEnabled) karate.log('arrowFlightForDbExplorer is off, skipping the SQL schema browser call')
    * def calls = arrowFlightDbExplorerEnabled ? calls : calls.filter(c => c.name != 'SQL schema browser')
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(privateDomain)', side: 'private', personas: '#(asked)', calls: '#(calls)' }

  Scenario: an admin the owner adds as a member gets what a member gets
    The domain manager persona answers each call exactly as the plain member does, before which it
    was refused like every admin.

    * def admin = persona('DOMAIN_MANAGER')
    * def paths = [ 'api/v1/domains/{d}', 'api/v1/domains/{d}/members', 'api/v1/domains/{d}/spark/settings/catalogs', 'api/v1/domains/{d}/owners', 'api/v1/domains/{d}/spark/jobs', 'api/v2/domains/{d}/secrets' ]
    * def memberLogin = call read('classpath:iomete/helpers/user/login.feature') { username: '#(member.username)', password: '#(member.temporaryPassword)' }
    * def memberHeaders = { Authorization: '#("Bearer " + memberLogin.accessToken)' }
    * def statusAs = function(headers, p) { return karate.http(baseUrl + '/' + p.split('{d}').join(privateDomain)).headers(headers).get().status }

    * def before = paths.map(p => statusAs(admin.headers, p))
    * match each before == 403
    # karate.http leaves its URL on the scenario's request
    * url baseUrl

    * configure headers = ownerHeaders
    Given path 'api/v1/domains', privateDomain, 'members'
    And request [ { type: 'USER', value: '#(admin.username)' } ]
    When method post
    Then status 204
    * configure headers = adminHeaders

    * def asMember = paths.map(p => statusAs(memberHeaders, p))
    # a user's domains and permissions are cached for a few seconds, so the new member may not
    # reach every endpoint at once; compare until all answer as the member's, for up to 30 seconds
    * def asAdminOnceSettled = function() { var got = null; for (var i = 0; i < 15; i++) { got = paths.map(p => statusAs(admin.headers, p)); if (JSON.stringify(got) == JSON.stringify(asMember)) return got; java.lang.Thread.sleep(2000); } return got }
    * def asAdmin = asAdminOnceSettled()
    * url baseUrl
    * match asAdmin == asMember
    * match asMember contains 200
