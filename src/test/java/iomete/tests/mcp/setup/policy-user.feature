@ignore
Feature: Onboard a plain user who may use MCP in one domain, and sign it in (setup for mcp-policy-checks).
  Admin calls only, apart from the login. The user gets no admin role: a Domain Manager holds every
  domain permission, which would hide the denials the policy checks look for. Call it with:
    karate.call('classpath:iomete/tests/mcp/setup/policy-user.feature',
                { username: 'karate-mcpp-...', domain: '<domain name>', role: '<domain role with mcp/use>', computeName: '<optional>' })
  The caller creates the role, and registers the user, role, membership and compute grant for its
  teardown before calling, so a failure part way leaves nothing behind. Returns:
    userToken  a login token (a JWT): MCP accepts it as a Bearer token, and it carries no token name or id
    email      the user's email, which a denial must not echo

  Scenario: create the user, add it to the domain with the role, then log in
    * def username = username.toLowerCase()
    * def computeName = karate.get('computeName', null)
    # only a new user comes with a password, so a leftover of an earlier attempt goes first
    * def cleared = call read('classpath:iomete/helpers/user/delete-user.feature') { username: '#(username)' }
    * def created = call read('classpath:iomete/helpers/user/create-user.feature') { username: '#(username)' }
    * match created.temporaryPassword == '#string'
    * def email = created.user.email

    # the members API wants the domain's id, the config carries its name
    Given url baseUrl
    And path 'api/v1/admin/domains'
    When method get
    Then status 200
    * def domainRecord = response.find(d => d.name == domain || d.id == domain)
    * match domainRecord == '#notnull'

    # 204 is what this answers; 409 = already a member
    Given url baseUrl
    And path 'api/v1/admin/domains', domainRecord.id, 'members'
    And request [ { type: 'USER', value: '#(username)' } ]
    When method post
    Then assert responseStatus == 201 || responseStatus == 204 || responseStatus == 409

    # the admin's view of a domain created seconds ago is cached, so a role call can answer 403 for a while
    * configure retry = { count: 15, interval: 2000 }
    Given url baseUrl
    And path 'api/v1/domains', domain, 'members', 'USER', username, 'roles'
    And request ['#(role)']
    And retry until responseStatus != 403
    When method post
    Then status 204

    * if (computeName) karate.call('classpath:iomete/helpers/compute/grant-compute-access.feature', { username: username, computeName: computeName, domain: domain })

    * def login = call read('classpath:iomete/helpers/user/login.feature') { username: '#(username)', password: '#(created.temporaryPassword)' }
    * def userToken = login.accessToken
