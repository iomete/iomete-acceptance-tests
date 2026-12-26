@ignore
Feature: Admin action — let the admin user work in this run's spark_catalog databases, invoked once per run via karate.callSingle.
  Every database the suite creates in spark_catalog is named karate_..., with the run id in it.
  A fresh install's default policy covers only spark_catalog.default, so without this policy the
  admin is refused CREATE DATABASE on them. Older installs' default (spark_catalog.*) already
  allows it, and then this policy changes nothing. The compute setups call it before they
  create a compute, so the policy is loaded when the compute starts.
  Named fixtures.runDatabasesPolicy, which make cleanup-run deletes. Replaces any existing policy
  of the same name (idempotent). Returns:
    policyName  the policy name
    policyId    the created policy id
    adminUser   the user the policy allows

  Scenario: admin creates (replaces) the allow policy on this run's databases
    Given url baseUrl
    And path 'api/v1/user'
    When method get
    Then status 200
    * def adminUser = response.username

    * def policyName = fixtures.runDatabasesPolicy
    * def databases = 'spark_catalog.karate_*' + runId + '*'
    * def allowPolicy =
      """
      {
        name: '#(policyName)',
        description: 'iomete-api-testing-suite: the admin user works in the spark_catalog databases of one run',
        resources: [ { databases: ['#(databases)'], tables: ['*'], columns: ['*'] } ],
        allowPolicyItems: [ { users: ['#(adminUser)'], accesses: ['ALL'] } ]
      }
      """
    * def policy = call read('classpath:iomete/helpers/security/create-policy.feature') { kind: 'access', policy: '#(allowPolicy)' }
    * def policyId = policy.policyId
