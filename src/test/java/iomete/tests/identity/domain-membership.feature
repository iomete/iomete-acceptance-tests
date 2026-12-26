@lock=api
Feature: Identity, an admin adds a user to a domain and removes them again

  The membership lives in the real identity store, so this checks the one round trip only it
  can answer: a user added to the domain is listed as a member, and is gone from the list once
  removed. Whether domain access is enforced for non-members depends on the target's
  domainBundleAuth setting (off by default), so it is not asserted here.

  Background:
    * url baseUrl
    * def username = 'karate-domain-member-' + runId
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }

    Given path 'api/v1/admin/domains'
    When method get
    Then status 200
    * def domainRecord = response.find(d => d.id == domain)
    * match domainRecord == '#notnull'
    * def membersPath = 'api/v1/admin/domains/' + domainRecord.id + '/members'

    # teardown, registered before the user exists so a failed setup still cleans up. It removes
    # the membership if the scenario left it and fails on any unexpected status, then always
    # attempts the user delete.
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        try {
          karate.call('classpath:iomete/helpers/domain/remove-domain-member.feature', { username: username });
        } finally {
          karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: username });
        }
      }
      """

    * def cleared = call read('classpath:iomete/helpers/user/delete-user.feature') { username: '#(username)' }
    * def created = call read('classpath:iomete/helpers/user/create-user.feature') { username: '#(username)' }

  Scenario: an added user is listed as a domain member, and removal takes them off the list
    Given path membersPath
    And request [ { type: 'USER', value: '#(username)' } ]
    When method post
    Then status 204

    Given path membersPath
    # searched by name: the default domain can hold more members than a page
    And param searchText = username
    And param size = 100
    When method get
    Then status 200
    * def added = response.items.filter(m => m.identity.value == username)
    * match added == [ { id: '#string', identity: { type: 'USER', value: '#(username)' } } ]

    Given path membersPath, added[0].id
    When method delete
    Then status 204

    Given path membersPath
    # searched by name: the default domain can hold more members than a page
    And param searchText = username
    And param size = 100
    When method get
    Then status 200
    * match response.items[*].identity.value !contains username
