@ignore
Feature: Grant admin roles to a data-plane user.
  Helper for tests that need a user with elevated privileges — call it with a username
  and one or more admin role enum names:
    karate.call('classpath:iomete/helpers/user/add-roles.feature',
                { username: 'karate-test-user', roles: ['IAM_MANAGER', 'DOMAIN_MANAGER'] })
  Valid roles: DOMAIN_MANAGER, IAM_MANAGER, SPARK_CATALOG_MANAGER,
  DATA_SECURITY_AND_AUDIT_MANAGER, COMPUTE_RESOURCES_MANAGER, ADMINISTRATION_MANAGER,
  READ_ONLY_ADMIN. The platform answers an unknown name with the same 409 as a role the user
  already has, so the helper fails unless every role reads back.
  Returns:
    roles  the user's roles after the grant, as returned by GET .../roles

  Scenario: grant the roles, then reload the user's roles
    * def username = username.toLowerCase()
    * def rolesPath = 'api/v1/admin/identity/users/' + username + '/roles'
    * def requested = roles

    Given url baseUrl
    And path rolesPath
    And request roles
    When method post
    # 200 = at least one granted; 409 = all already held, or a name the platform does not know
    Then assert responseStatus == 200 || responseStatus == 409

    Given url baseUrl
    And path rolesPath
    When method get
    Then status 200
    * def roles = response
    * def held = roles.map(r => r.name)
    * def missing = requested.filter(r => held.indexOf(r) < 0)
    * if (missing.length > 0) karate.fail('user ' + username + ' did not get the roles ' + missing + ': unknown role names?')
