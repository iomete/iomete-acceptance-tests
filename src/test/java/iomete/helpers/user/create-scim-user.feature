@ignore
Feature: Create a user through SCIM, so the identity provider owns it.
  SCIM changes the email only of users it created, so tests of an email sync need one of these
  rather than a user from create-user.feature. Replaces a user left under the same name. Call it with:
    karate.call('classpath:iomete/helpers/user/create-scim-user.feature', { username: 'karate-idp-user' })
  Returns:
    username  the created username (lowercased, as the API stores it)
    user      the full user record from GET .../users/{username}

  Scenario: create the user through SCIM, then load its record
    * def username = username.toLowerCase()
    * def email = karate.get('email', username + '@iomete.test')
    * karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: username })

    Given url baseUrl
    And path 'api/v1/admin/identity/scim/v2/Users'
    And header Content-Type = 'application/scim+json'
    And request { schemas: ['urn:ietf:params:scim:schemas:core:2.0:User'], userName: '#(username)', name: { givenName: '#(username)', familyName: 'test-user' }, emails: [ { value: '#(email)', primary: true } ] }
    When method post
    Then status 201

    Given url baseUrl
    And path 'api/v1/admin/identity/users', username
    When method get
    Then status 200
    * def user = response.item
    * match user.email == email
