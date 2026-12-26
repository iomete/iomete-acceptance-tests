@lock=security
Feature: Data security — a user reads a view over a table they are denied

  A permanent view is authorized as an object of its own: a user allowed the view reads it
  without any access to the tables behind it, which is what lets an admin share a curated
  slice of a table.

  Background:
    * url baseUrl
    * def ctx = karate.callSingle('classpath:iomete/tests/data-security/setup/security-user.feature', { domain: domain })
    * def user = ctx.user
    * def database = ctx.database
    * def computeName = ctx.computeName
    * def userToken = ctx.userToken
    * def salaries = read('classpath:iomete/tests/data-security/setup/data/salaries.json')
    * def view = database + '.salaries_summary'
    * def runQuery = function(statement){ return karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { computeName: computeName, statement: statement }).result }

    # admin: a deny on salaries for the user, with the name its helper gives it
    * def deny = call read('classpath:iomete/tests/data-security/setup/policies/deny-salaries-policy.feature') { user: '#(user)', database: '#(database)' }
    * def policyName = deny.policyName

    # teardown before the view exists, so a failed step leaves nothing: policy, then view, as admin
    * configure afterScenario =
      """
      function() {
        var errors = [];
        var steps = [
          function(){ karate.call('classpath:iomete/helpers/security/delete-policy.feature', { kind: 'access', name: policyName }) },
          function(){ runQuery('DROP VIEW IF EXISTS ' + view) }
        ];
        for (var i = 0; i < steps.length; i++) {
          try { steps[i](); } catch (e) { errors.push(String(e)); }
        }
        if (errors.length > 0) karate.fail('teardown failed:\n' + errors.join('\n'));
      }
      """

    # admin: a view over salaries, which the user's allow policy on the whole security database covers
    * runQuery('CREATE OR REPLACE VIEW ' + view + ' AS SELECT customer_id, base_salary + bonus AS total FROM ' + database + '.salaries')

  Scenario: the user is refused the salaries table but reads the view built on it
    The direct read is retried until the deny reaches the compute, so the view read after it
    runs under the deny.
    * def directStmt = 'SELECT * FROM ' + database + '.salaries'
    * def isDenied = function(r){ return r.status == 'FAILED' }
    * def direct = call read('classpath:iomete/helpers/query/run-query-v2-as.feature') { userToken: '#(userToken)', computeName: '#(computeName)', statement: '#(directStmt)', predicate: '#(isDenied)', attempts: 15 }
    * match direct.status == 'FAILED'
    * match direct.queryResponse.errorMessage contains 'Permission denied'

    * def viewStmt = 'SELECT customer_id, total FROM ' + view + ' ORDER BY customer_id'
    * def viewed = call read('classpath:iomete/helpers/query/run-query-v2-as.feature') { userToken: '#(userToken)', computeName: '#(computeName)', statement: '#(viewStmt)' }
    * match viewed.status == 'COMPLETED'
    # result values are flattened row by row: [id1, total1, id2, total2, ...]
    * def flatten = function(){ var a = []; salaries.forEach(function(s){ a.push(s.customer_id, s.base_salary + s.bonus) }); return a }
    * def expected = flatten()
    * match viewed.resultData.values == expected
