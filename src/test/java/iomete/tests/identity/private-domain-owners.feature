@lock=api
Feature: Private domain owners, managed by the owners themselves and never by the admin

  A private domain's owners add, remove and hand over ownership through the domain API, and the
  admin can edit the domain but not its owners. One journey as the owners of a fresh private
  domain, and one as the admin editing it through v1 and v2.

  Private domains arrived in 4.0.3 and can only be created with the `privateDomains` rollout
  flag on, so both scenarios skip on older platforms, and where the flag is off and
  IOMETE_PRIVATE_DOMAINS_SET_FLAG is not true to turn it on (dev, release, a customer install).

  Not tested here: a user who does not exist or is not a person as an owner, and the admin
  outside the domain. They stay in iom-identity's tests.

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

    Given path 'api/v1/user'
    When method get
    Then status 200
    * def adminUser = response.username

    # per attempt: a deleted domain keeps its id reserved, and a retry runs under the same run id
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def privateDomain = 'karate-priv-' + runId + '-' + suffix
    * def ownerUser = 'karate-priv-owner-' + runId + '-' + suffix
    * def memberUser = 'karate-priv-member-' + runId + '-' + suffix
    * def plainUser = 'karate-priv-plain-' + runId + '-' + suffix
    * def ownersPath = 'api/v1/domains/' + privateDomain + '/owners'

    # teardown: the domain, then the users. Every step runs, and one failure fails the run
    * configure afterScenario =
      """
      function() {
        // the scenario may end signed in as an owner, and deleting users is the admin's call
        karate.configure('headers', adminHeaders);
        var errors = [];
        var step = function(label, fn) { try { fn(); } catch (e) { errors.push(label + ': ' + e); } };
        step('domain', function() {
          var res = karate.http(baseUrl + '/api/v1/admin/domains/' + privateDomain).headers(adminHeaders).delete();
          if (res.status != 204 && res.status != 400 && res.status != 404) throw 'HTTP ' + res.status;
        });
        [ownerUser, memberUser, plainUser].forEach(function(u) {
          step('user ' + u, function() { karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: u }); });
        });
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

    * def priv = call read('classpath:iomete/helpers/domain/create-private-domain.feature') { domainId: '#(privateDomain)', owner: '#(ownerUser)' }
    * def owner = priv.owner
    * def ownerHeaders = priv.ownerHeaders
    # the create answers with the owner it was given
    * match priv.createdDomain.response.owners == ['#(owner)']
    * def signIn =
      """
      function(username) {
        karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: username });
        var created = karate.call('classpath:iomete/helpers/user/create-user.feature', { username: username });
        var login = karate.call('classpath:iomete/helpers/user/login.feature', { username: created.username, password: created.temporaryPassword });
        return { username: created.username, headers: { Authorization: 'Bearer ' + login.accessToken } };
      }
      """

  Scenario: owners add, hand over and remove ownership, and the last owner cannot leave
    A member who is not an owner is refused (403), so membership does not make an owner. The
    journey ends with the creating owner as the only owner again, which the run's cleanup relies on.

    * def member = signIn(memberUser)
    * def plain = signIn(plainUser)

    * configure headers = ownerHeaders
    Given path ownersPath
    When method get
    Then status 200
    And match response == { owners: ['#(owner)'] }

    # a plain member of the domain cannot change its owners
    Given path 'api/v1/domains', privateDomain, 'members'
    And request [ { type: 'USER', value: '#(plain.username)' } ]
    When method post
    Then status 204
    * configure headers = plain.headers
    # a user's domains are cached for a few seconds, so the new member may not reach the domain at once
    * configure retry = { count: 15, interval: 2000 }
    Given path ownersPath
    And request { username: '#(member.username)' }
    And retry until responseStatus != 403 || karate.toString(response).indexOf('Only the owners') >= 0
    When method post
    Then status 403
    And match karate.toString(response) contains 'Only the owners'

    # an owner adds a second owner, who then sees the list
    * configure headers = ownerHeaders
    Given path ownersPath
    And request { username: '#(member.username)' }
    When method post
    Then status 200
    And match response.owners contains only ['#(owner)', '#(member.username)']

    * configure headers = member.headers
    Given path ownersPath
    And retry until responseStatus != 403
    When method get
    Then status 200
    And match response.owners contains only ['#(owner)', '#(member.username)']

    # the second owner hands their ownership to the plain member
    Given path ownersPath, 'transfer'
    And request { username: '#(plain.username)' }
    When method post
    Then status 200
    And match response.owners contains only ['#(owner)', '#(plain.username)']

    # the first owner removes the new one, and cannot remove themselves as the last owner
    * configure headers = ownerHeaders
    Given path ownersPath, plain.username
    When method delete
    Then status 200
    And match response == { owners: ['#(owner)'] }

    Given path ownersPath, owner
    When method delete
    Then status 400

    Given path ownersPath
    When method get
    Then status 200
    And match response == { owners: ['#(owner)'] }

  Scenario: the admin edits a private domain through v1 and v2, but cannot change its owners
    Name, description and color change through both API versions and read back, with the private
    mark and the owner list kept. Naming any other owner is refused (403) on both.

    * configure headers = adminHeaders
    Given path 'api/v1/admin/domains', privateDomain
    When method get
    Then status 200
    And match response contains { isPrivate: true, owners: ['#(owner)'] }
    * def current = response

    # v1
    Given path 'api/v1/admin/domains', privateDomain
    And request { name: '#(privateDomain + " v1")', description: 'edited through v1', colorHex: '#3b82f6', owners: '#(current.owners)' }
    When method put
    Then status 200

    Given path 'api/v1/admin/domains', privateDomain
    When method get
    Then status 200
    And match response contains { name: '#(privateDomain + " v1")', description: 'edited through v1', colorHex: '#3b82f6', isPrivate: true }
    And match response.owners == ['#(owner)']

    Given path 'api/v1/admin/domains', privateDomain
    And request { name: '#(privateDomain)', colorHex: '#3b82f6', owners: ['#(adminUser)'] }
    When method put
    Then status 403

    # v2
    Given path 'api/v2/admin/domains', privateDomain
    And request { name: '#(privateDomain + " v2")', description: 'edited through v2', colorHex: '#22c55e', owner: { id: '#(owner)', type: 'USER' } }
    When method put
    Then status 200

    Given path 'api/v1/admin/domains', privateDomain
    When method get
    Then status 200
    And match response contains { name: '#(privateDomain + " v2")', description: 'edited through v2', colorHex: '#22c55e', isPrivate: true }
    And match response.owners == ['#(owner)']

    Given path 'api/v2/admin/domains', privateDomain
    And request { name: '#(privateDomain)', owner: { id: '#(adminUser)', type: 'USER' } }
    When method put
    Then status 403

    Given path 'api/v1/admin/domains', privateDomain
    When method get
    Then status 200
    And match response.owners == ['#(owner)']
