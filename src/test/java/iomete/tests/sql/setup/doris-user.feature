@ignore
Feature: The user the Doris features query as, invoked once per run via karate.callSingle.
  Doris keeps the names root and admin for its own super users and refuses an IOMETE identity of
  either name, so the suite's admin cannot query a Doris compute. This user is granted compute
  access on the bundle the Doris computes are created in (create-doris-compute.feature), so it
  can use every Doris compute of the run. Data access comes from the maintenance catalog's
  allow-all policy. Run-owned, named fixtures.dorisUser, and removed by make cleanup-run.
  Returns user and userToken.

  Scenario: onboard the user and hand back an access token
    * karate.callSingle('classpath:iomete/helpers/domain/ensure-domain.feature', { domain: domain })
    * def user = fixtures.dorisUser
    # a fresh password each setup, so nobody can sign in as this user from a known value
    * def password = 'Karate-' + java.util.UUID.randomUUID() + '!1'
    * def created = call read('classpath:iomete/helpers/user/create-user.feature') { username: '#(user)' }
    * def pwd = call read('classpath:iomete/helpers/user/set-password.feature') { username: '#(user)', password: '#(password)' }
    # an admin role, which minting an access token needs
    * def roles = call read('classpath:iomete/helpers/user/add-roles.feature') { username: '#(user)', roles: ['DOMAIN_MANAGER'] }

    Given url baseUrl
    And path 'api/v1/bundles'
    And params { scope: 'OWNED', domain: '#(domain)' }
    When method get
    Then status 200
    * def bundleId = response.items[0].bundleId
    # a duplicate grant errors, so any earlier one goes first
    * def revoked = call read('classpath:iomete/helpers/user/revoke-bundle-grant.feature') { bundleId: '#(bundleId)', username: '#(user)' }
    * def grant = { COMPUTE: { users: {}, groups: {} } }
    * eval grant.COMPUTE.users[user] = ['VIEW', 'EXECUTE', 'CONSUME']
    Given url baseUrl
    And path 'api/v1/bundles', bundleId, 'permissions'
    And request grant
    When method post
    Then assert responseStatus == 204 || responseStatus == 200

    * def token = call read('classpath:iomete/helpers/user/get-access-token.feature') { username: '#(user)', password: '#(password)' }
    * def userToken = token.accessToken
