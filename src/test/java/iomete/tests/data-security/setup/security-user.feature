@ignore
Feature: Shared onboarded query-user for data-security enforcement tests.
  Invoked once per run via karate.callSingle. Provisions karate-security-user so any
  enforcement test (deny / mask / row-filter / ...) can run a real query AS that user and
  observe Ranger enforcement. Onboarding = create + known password + an admin role (needed
  to mint an access token; does NOT make the user a Ranger superuser) + compute access +
  an allow policy on the security database (see allow-security-db-policy.feature). The setup
  waits until the user can read customers, so no feature starts before that policy is active.
  Also ensures the tables exist and the compute is warm (via security-db). Returns:
    user         the username
    userToken    an access token that runs queries AS the user (X-API-Token / Bearer)
    computeName  the warmed compute to target
    database     the seeded security database

  Scenario: onboard the user and hand back a ready-to-use access token
    * def sec = karate.callSingle('classpath:iomete/tests/data-security/setup/security-db.feature', { domain: domain })
    * def computeName = sec.computeName
    * def database = sec.database
    * def user = fixtures.securityUser
    * def password = 'Karate123!@#'

    * def created = call read('classpath:iomete/helpers/user/create-user.feature') { username: '#(user)' }
    * def pwd = call read('classpath:iomete/helpers/user/set-password.feature') { username: '#(user)', password: '#(password)' }
    * def roles = call read('classpath:iomete/helpers/user/add-roles.feature') { username: '#(user)', roles: ['DOMAIN_MANAGER'] }
    * def access = call read('classpath:iomete/helpers/compute/grant-compute-access.feature') { username: '#(user)', computeName: '#(computeName)', domain: '#(domain)' }
    * def allow = call read('classpath:iomete/tests/data-security/setup/policies/allow-security-db-policy.feature') { user: '#(user)', database: '#(database)' }
    * def token = call read('classpath:iomete/helpers/user/get-access-token.feature') { username: '#(user)', password: '#(password)' }
    * def userToken = token.accessToken

    # Ranger loads a new policy on a delay (~10s): wait until the user can read, as itself
    * def statement = 'SELECT id FROM ' + database + '.customers LIMIT 1'
    * def canRead = function(r){ return r.status == 'COMPLETED' }
    * def probe = call read('classpath:iomete/helpers/query/run-query-v2-as.feature') { userToken: '#(userToken)', computeName: '#(computeName)', statement: '#(statement)', predicate: '#(canRead)', attempts: 15 }
    * if (probe.status != 'COMPLETED') karate.fail(user + ' still cannot read ' + database + '.customers after its allow policy ' + allow.policyName + ' was created: ' + (probe.queryResponse ? probe.queryResponse.errorMessage : 'submit answered ' + probe.submitStatus))
