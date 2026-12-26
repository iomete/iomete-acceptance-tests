@lock=api
Feature: Admin-managed domain, admins work in it as before private domains

  Private domains must change nothing for an admin-managed domain. The domain's own endpoints are
  checked as every admin role, as in `private-domain-admin-denials.feature`; each other area as
  the super admin and the roles that own it. Needs no private domain. Runs from 4.1.0, which
  stopped admins without a domain role inheriting a domain's default role.

  Background:
    * url baseUrl
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * if (!platformAtLeast('4.1.0')) karate.log('platform ' + platformVersion + ' predates the 4.1.0 domain membership rules, skipping')
    * if (!platformAtLeast('4.1.0')) karate.abort()
    * if (!adminManagedDomainsAllowed) karate.log('private domains are on without dev mode, so no admin-managed domain can be created, skipping')
    * if (!adminManagedDomainsAllowed) karate.abort()

    * def personas = karate.callSingle('classpath:iomete/helpers/user/admin-personas.feature').personas
    * def only = function(names) { return personas.filter(p => names.indexOf(p.name) >= 0) }
    # per attempt: a deleted domain keeps its id reserved, and a retry runs under the same run id
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def managedDomain = 'karate-am-' + runId + '-' + suffix
    # users carry the suffix too: a user re-created under the previous scenario's name keeps that
    # scenario's cached domain list for a few seconds on some replicas
    * def memberUser = 'karate-am-member-' + runId + '-' + suffix
    * def idpUser = 'karate-am-idp-' + runId + '-' + suffix
    * def plainUser = 'karate-am-plain-' + runId + '-' + suffix
    * def groupName = 'karate-am-group-' + runId + '-' + suffix
    * def made = { catalog: null }

    # teardown: the secrets the admins saved, the domain, the catalog, the group and the users.
    # Every step runs, and one failure fails the run
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        var step = function(label, fn) { try { fn(); } catch (e) { errors.push(label + ': ' + e); } };
        var remove = function(label, path) {
          step(label, function() {
            var res = karate.http(baseUrl + '/' + path).headers(adminHeaders).delete();
            if (res.status >= 300 && res.status != 404) throw 'HTTP ' + res.status + ' ' + karate.toString(res.body);
          });
        };
        ['super-admin', 'domain-manager'].forEach(function(p) { remove('secret karate-' + p, 'api/v2/domains/' + managedDomain + '/secrets/karate-' + p); });
        step('domain', function() {
          var r = karate.call('classpath:iomete/helpers/domain/delete-domain.feature', { domain: managedDomain });
          if (r.failed.length > 0) throw r.failed.join(', ');
        });
        if (made.catalog) remove('catalog ' + made.catalog, 'api/v1/admin/spark/settings/catalogs/' + made.catalog);
        remove('group ' + groupName, 'api/v1/admin/identity/groups/' + groupName);
        [memberUser, idpUser, plainUser].forEach(function(u) {
          step('user ' + u, function() { karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: u }); });
        });
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

    * call read('classpath:iomete/helpers/domain/create-domain.feature') { domainId: '#(managedDomain)' }
    * def member = call read('classpath:iomete/helpers/user/create-user.feature') { username: '#(memberUser)' }
    * def plain = call read('classpath:iomete/helpers/user/create-user.feature') { username: '#(plainUser)' }
    # the admin's domain list is cached, so a domain created a moment ago can answer 403 for a few seconds
    * configure retry = { count: 15, interval: 2000 }
    Given path 'api/v1/domains', managedDomain, 'members'
    And request [ { type: 'USER', value: '#(member.username)' } ]
    And retry until responseStatus != 403
    When method post
    Then status 204
    # each user's domain list is cached, so the domain manager waits the same way
    * def manager = personas.find(p => p.name == 'DOMAIN_MANAGER')
    * def membersPath = baseUrl + '/api/v1/domains/' + managedDomain + '/members'
    * def managerSettled = function() { if (!manager) return true; for (var i = 0; i < 15; i++) { if (karate.http(membersPath).headers(manager.headers).get().status != 403) return true; java.lang.Thread.sleep(2000) } return false }
    * if (!managerSettled()) karate.fail('the domain manager is still refused ' + managedDomain + ' after 30s')
    * url baseUrl

  Scenario: admins work in an admin-managed domain's own endpoints as before
    The super admin and a domain manager read and change the domain like members. Every other
    admin role is refused the domain's members, roles, catalogs, Spark jobs and secrets, as any
    user outside the domain is, and reads only the domain itself and a member's roles.

    Given path 'api/v2/domains', domain, 'data-catalog/enabled'
    When method get
    # 204 answers, 501 has no search backend; anything else is a fault, not a reason to skip search
    * if (responseStatus != 204 && responseStatus != 501) karate.fail('data-catalog/enabled answered ' + responseStatus + ', expected 204 or 501')
    * def searchEnabled = responseStatus == 204
    * def calls = read('classpath:iomete/helpers/domain/domain-access-calls.js')({ member: member.username, plain: plain.username, searchEnabled: searchEnabled })
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(managedDomain)', side: 'managed', personas: '#(personas)', calls: '#(calls)' }

  Scenario: admins see an admin-managed domain's users and groups
    The admin's member list of an admin-managed domain lists its groups, which a private domain's
    never does. Asked as the super admin and the Read-Only Admin.

    Given path 'api/v1/admin/identity/groups'
    And request { name: '#(groupName)' }
    When method post
    Then status 201
    Given path 'api/v1/domains', managedDomain, 'members'
    And request [ { type: 'GROUP', value: '#(groupName)' } ]
    When method post
    Then status 204

    * def listsBoth = function(b) { return b.items.some(m => m.identity.type == 'GROUP' && m.identity.value == groupName) && b.items.some(m => m.identity.type == 'USER' && m.identity.value == member.username) }
    * def listsGroup = function(b) { return b.items.length == 1 && b.items[0].identity.value == groupName }
    * def calls =
      """
      ([
        { name: 'admin member list', method: 'get', path: 'api/v1/admin/domains/{d}/members',
          managed: { '*': { status: 200, check: listsBoth } } },
        { name: 'admin group list', method: 'get', path: 'api/v1/admin/domains/{d}/members?type=GROUP',
          managed: { '*': { status: 200, check: listsGroup } } }
      ])
      """
    * def asked = only(['SUPER_ADMIN', 'READ_ONLY_ADMIN'])
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(managedDomain)', side: 'managed', personas: '#(asked)', calls: '#(calls)' }

  Scenario: admins still reset the password and sync the email of an admin-managed domain's member
    The super admin and an IAM manager reset the member's password and replace an email through
    SCIM, which changes only the email of users it created, so of a second member made through
    SCIM. The email reads back changed. The Read-Only Admin may not.

    * def idp = call read('classpath:iomete/helpers/user/create-scim-user.feature') { username: '#(idpUser)' }
    Given path 'api/v1/domains', managedDomain, 'members'
    And request [ { type: 'USER', value: '#(idp.username)' } ]
    When method post
    Then status 204

    * def username = member.username
    * def needsIam = { status: 403, errorCode: 'FORBIDDEN' }
    * def password = 'Karate-' + java.util.UUID.randomUUID() + '!1'
    * def newEmail = 'karate-am-synced-' + runId + '-' + suffix + '@iomete.test'
    * def scimUser = ({ schemas: ['urn:ietf:params:scim:schemas:core:2.0:User'], userName: idp.username, name: { givenName: idp.username, familyName: 'test-user' }, emails: [ { value: newEmail, primary: true } ] })
    * def calls =
      """
      ([
        { name: 'reset password', method: 'patch', path: 'api/v1/admin/identity/users/' + username + '/reset-password',
          body: { newPassword: password, confirmPassword: password, temporary: false },
          managed: { SUPER_ADMIN: 204, IAM_MANAGER: 204, '*': needsIam } },
        { name: 'SCIM replace', method: 'put', path: 'api/v1/admin/identity/scim/v2/Users/' + idp.username,
          body: scimUser, headers: { 'Content-Type': 'application/scim+json' }, managed: { SUPER_ADMIN: 200, IAM_MANAGER: 200 } }
      ])
      """
    * def asked = only(['SUPER_ADMIN', 'IAM_MANAGER', 'READ_ONLY_ADMIN'])
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(managedDomain)', side: 'managed', personas: '#(asked)', calls: '#(calls)' }

    Given path 'api/v1/admin/identity/users', idp.username
    When method get
    Then status 200
    And match response.item.email == newEmail

  Scenario: a catalog outside any private domain stays in the admin's schema browser and table maintenance
    An admin-made catalog with placeholder keys: creating one never contacts storage, and an empty
    catalog lists no namespaces. Asked as the super admin, a Spark catalog manager and the
    Read-Only Admin, and refused to an IAM manager.

    Given path 'api/v1/admin/spark/settings/catalogs'
    When method get
    Then status 200
    * def builtIn = response.items.find(c => c.name == 'spark_catalog')
    * def catalogName = 'karate_am_' + runId + '_' + suffix
    * def catalogDir = builtIn.lakehouseDir.replace(/\/+$/, '') + '/' + catalogName
    Given path 'api/v1/admin/spark/settings/catalogs'
    And request { name: '#(catalogName)', lakehouseDir: '#(catalogDir)', catalogType: { type: 'iceberg', subtype: 'rest', classification: 'internal' }, credentials: { accessKey: 'karate-placeholder-access-key', secretKey: 'karate-placeholder-secret-key' } }
    When method post
    Then status 200
    * set made.catalog = catalogName
    # iom-cluster caches the catalog configs the schema server loads for 10s and nothing clears
    # that cache on a create, so the new catalog answers 500 CATALOG_NOT_FOUND for up to 10s
    * configure retry = { count: 15, interval: 2000 }
    Given path 'api/v1/admin/schema/catalogs', catalogName, 'namespaces'
    And retry until responseStatus == 200
    When method get
    Then status 200

    * def needsCatalogManager = { status: 403, errorCode: 'FORBIDDEN' }
    * def isConfig = function(b) { return b.catalog == catalogName }
    * def calls =
      """
      ([
        { name: 'schema browser', method: 'get', path: 'api/v1/admin/schema/catalogs/' + catalogName + '/namespaces',
          managed: { '*': { status: 200, check: function(b) { return b.length == 0 } } } },
        { name: 'SQL schema browser', method: 'get', path: 'api/v2/admin/sql/schema/catalogs/' + catalogName + '/namespaces',
          managed: { '*': { status: 200, check: function(b) { return b.length == 0 } } } },
        { name: 'table maintenance', method: 'get', path: 'api/v1/admin/compaction/catalogs/' + catalogName + '/config',
          managed: { SUPER_ADMIN: { status: 200, check: isConfig }, SPARK_CATALOG_MANAGER: { status: 200, check: isConfig }, READ_ONLY_ADMIN: { status: 200, check: isConfig }, '*': needsCatalogManager } }
      ])
      """
    * def asked = only(['SUPER_ADMIN', 'SPARK_CATALOG_MANAGER', 'READ_ONLY_ADMIN', 'IAM_MANAGER'])
    # iom-sql's schema routes answer 409 while the arrowFlightForDbExplorer flag is off
    * if (!arrowFlightDbExplorerEnabled) karate.log('arrowFlightForDbExplorer is off, skipping the SQL schema browser call')
    * def calls = arrowFlightDbExplorerEnabled ? calls : calls.filter(c => c.name != 'SQL schema browser')
    * call read('classpath:iomete/helpers/domain/check-domain-access.feature') { domainId: '#(managedDomain)', side: 'managed', personas: '#(asked)', calls: '#(calls)' }
