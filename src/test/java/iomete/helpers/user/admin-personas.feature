@ignore
Feature: One signed-in user for each admin role, and the super admin (helper).
  The features that check what each admin may do in a domain act as every admin there is: the
  super admin (the run's own admin) and one user per assignable admin role, Read-Only Admin
  included. The roles are the ones the platform lists; one it lists that fixtures.adminPersonas
  does not name fails the run, so a new role is never left unasked. The users are named there,
  created once per run and removed by `make cleanup-run`. A user left by an earlier attempt under
  the same run id is created again, since only a new user comes with a password. Each signs in
  with an access token, which outlives a run, unlike a login token.
  Call it with:
    karate.callSingle('classpath:iomete/helpers/user/admin-personas.feature')
  Returns:
    personas  [{ name, username, headers }]: name is the role, or SUPER_ADMIN for the run's admin

  Scenario: create and sign in a user per admin role
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    Given url baseUrl
    And path 'api/v1/user'
    When method get
    Then status 200
    * def personas = [ { name: 'SUPER_ADMIN', username: '#(response.username)', headers: '#(adminHeaders)' } ]

    # the roles the platform has; a fixture role it lacks is skipped
    Given url baseUrl
    And path 'api/v1/admin/identity/roles'
    When method get
    Then status 200
    * def platformRoles = response.map(r => r.value)
    * def unnamed = platformRoles.filter(r => !fixtures.adminPersonas[r])
    * if (unnamed.length > 0) karate.fail('admin roles with no persona in fixtures.adminPersonas: ' + unnamed.join(', '))
    * def roles = Object.keys(fixtures.adminPersonas).filter(r => platformRoles.indexOf(r) >= 0)
    * def absent = Object.keys(fixtures.adminPersonas).filter(r => platformRoles.indexOf(r) < 0)
    * if (absent.length > 0) karate.log('admin roles this platform does not have, not asked: ' + absent.join(', '))
    * def signIn =
      """
      function(role) {
        var username = fixtures.adminPersonas[role];
        karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: username });
        var created = karate.call('classpath:iomete/helpers/user/create-user.feature', { username: username });
        karate.call('classpath:iomete/helpers/user/add-roles.feature', { username: username, roles: [role] });
        var minted = karate.call('classpath:iomete/helpers/user/get-access-token.feature', { username: username, password: created.temporaryPassword, tokenName: 'karate-persona-' + runId });
        personas.push({ name: role, username: created.username, headers: { 'X-API-Token': minted.accessToken, Authorization: 'Bearer ' + minted.accessToken } });
      }
      """
    * karate.forEach(roles, signIn)
