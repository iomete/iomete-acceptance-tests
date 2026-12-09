@ignore
Feature: Admin action — let the security user read every table of the security database.
  The data-security features check that a deny, mask or row filter changes what the user can
  read, so the user must be able to read the tables without them. The platform's default
  policy grants every user access to spark_catalog.*, but an install can remove or narrow it,
  and then every read fails and no mask or filter can be shown. This policy grants the access
  itself. A deny policy still wins over it, so the deny features are unaffected.
  Call it with the target user and database:
    karate.call('classpath:iomete/tests/data-security/setup/policies/allow-security-db-policy.feature',
                { user: 'karate-security-user', database: 'spark_catalog.karate_security_db' })
  Named fixtures.securityPolicy, which make cleanup-run deletes. Replaces any existing policy of
  the same name (idempotent). Returns:
    policyName  the policy name
    policyId    the created policy id

  Scenario: admin creates (replaces) the allow policy on the security database
    * def policyName = fixtures.securityPolicy
    * def allowPolicy =
      """
      {
        name: '#(policyName)',
        description: 'iomete-api-testing-suite: the security user reads the security database of one run',
        resources: [ { databases: ['#(database)'], tables: ['*'], columns: ['*'] } ],
        allowPolicyItems: [ { users: ['#(user)'], accesses: ['ALL'] } ]
      }
      """
    * def policy = call read('classpath:iomete/helpers/security/create-policy.feature') { kind: 'access', policy: '#(allowPolicy)' }
    * def policyId = policy.policyId
