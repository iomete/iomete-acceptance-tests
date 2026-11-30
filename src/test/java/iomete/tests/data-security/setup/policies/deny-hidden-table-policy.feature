@ignore
Feature: Admin action — create a deny-all access policy on one table for a user, named for the listing test.
  Same body as deny-json-table-policy, under a name of its own so the two features of one run
  never replace each other's policy. Call with { user, database, table }, the database as 'catalog.database':
  the policy API reads a name without the catalog as a catalog name, so the deny would match nothing.
  Returns: policyName (for teardown), policyId.

  Scenario: admin creates (replaces) the deny-all policy on the given table
    * def policyName = 'karate-deny-hidden-table-' + runId
    * def denyPolicy =
      """
      {
        name: '#(policyName)',
        description: 'iomete-api-testing-suite: deny all operations on the only table of a database, to check the table listing hides it',
        resources: [ { databases: ['#(database)'], tables: ['#(table)'], columns: ['*'] } ],
        denyPolicyItems: [ { users: ['#(user)'], accesses: ['ALL'] } ]
      }
      """
    * def policy = call read('classpath:iomete/helpers/security/create-policy.feature') { kind: 'access', policy: '#(denyPolicy)' }
    * def policyId = policy.policyId
