@ignore
Feature: Remove a user's membership of the run's domain.
  Teardown helper for a user made a member through grant-domain-permissions.feature or a direct
  POST. Call it with:
    karate.call('classpath:iomete/helpers/domain/remove-domain-member.feature', { username: 'karate-member' })
  The membership is found by name, so a domain with more members than one page still finds it.
  Does nothing if the user is not a member.

  Scenario: delete the user's membership if it exists
    * def username = username.toLowerCase()

    # the config carries the domain name; the members API wants its id
    Given url baseUrl
    And path 'api/v1/admin/domains'
    When method get
    Then status 200
    * def domainRecord = response.find(d => d.id == domain)
    * match domainRecord == '#notnull'

    # searchText matches any part of the name, so keep the exact one; a user is a member once
    Given url baseUrl
    And path 'api/v1/admin/domains', domainRecord.id, 'members'
    And param type = 'USER'
    And param searchText = username
    When method get
    Then status 200
    * def membership = response.items.find(m => m.identity.value == username)
    * if (!membership) karate.abort()

    Given url baseUrl
    And path 'api/v1/admin/domains', domainRecord.id, 'members', membership.id
    When method delete
    Then assert responseStatus == 204 || responseStatus == 404
