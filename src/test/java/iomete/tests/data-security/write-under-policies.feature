@lock=security
Feature: Data security — a user's writes stay inside their row filter and column mask

  A row filter and a column mask also hold when the user writes: an UPDATE changes only the
  rows the user can see, a masked column cannot be overwritten, and a table the user copies
  holds the masked values, not the real ones.
  The scenario writes to a copy of customers of its own, so the seeded table stays as the
  fixture says for the other features.

  Background:
    * url baseUrl
    * def ctx = karate.callSingle('classpath:iomete/tests/data-security/setup/security-user.feature', { domain: domain })
    * def user = ctx.user
    * def database = ctx.database
    * def computeName = ctx.computeName
    * def userToken = ctx.userToken
    * def customers = read('classpath:iomete/tests/data-security/setup/data/customers.json')
    * def amer = customers.filter(c => c.region == 'AMER')
    * def target = database + '.customers_writes'
    * def copy = database + '.customers_copy'
    * def runQuery = function(statement){ return karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { computeName: computeName, statement: statement }).result }
    * def runAsUser = function(statement){ return karate.call('classpath:iomete/helpers/query/run-query-v2-as.feature', { userToken: userToken, computeName: computeName, statement: statement }) }

    # teardown first, so a failed step leaves nothing: policies, then tables, as admin
    * def filterName = 'karate-filter-writes-e2e-' + runId
    * def maskName = 'karate-mask-writes-e2e-' + runId
    * configure afterScenario =
      """
      function() {
        var errors = [];
        var steps = [
          function(){ karate.call('classpath:iomete/helpers/security/delete-policy.feature', { kind: 'filter', name: filterName }) },
          function(){ karate.call('classpath:iomete/helpers/security/delete-policy.feature', { kind: 'mask', name: maskName }) },
          function(){ runQuery('DROP TABLE IF EXISTS ' + copy + ' PURGE') },
          function(){ runQuery('DROP TABLE IF EXISTS ' + target + ' PURGE') }
        ];
        for (var i = 0; i < steps.length; i++) {
          try { steps[i](); } catch (e) { errors.push(String(e)); }
        }
        if (errors.length > 0) karate.fail('teardown failed:\n' + errors.join('\n'));
      }
      """

    # admin: the scenario's own copy of customers, filtered to AMER and with email hash-masked for the user
    * runQuery('DROP TABLE IF EXISTS ' + copy + ' PURGE')
    * runQuery('CREATE OR REPLACE TABLE ' + target + ' AS SELECT * FROM ' + database + '.customers')
    * def filterPolicy =
      """
      {
        name: '#(filterName)',
        description: 'iomete-api-testing-suite: restrict the written table to the AMER region for the user',
        resources: [ { database: '#(database)', table: 'customers_writes' } ],
        rowFilterPolicyItems: [ { filterExpr: "region = 'AMER'", users: ['#(user)'] } ]
      }
      """
    * def maskPolicy =
      """
      {
        name: '#(maskName)',
        description: 'iomete-api-testing-suite: hash-mask the email column of the written table for the user',
        resources: [ { database: '#(database)', table: 'customers_writes', column: 'email' } ],
        dataMaskPolicyItems: [ { dataMaskType: 'MASK_HASH', users: ['#(user)'] } ]
      }
      """
    * def filter = call read('classpath:iomete/helpers/security/create-policy.feature') { kind: 'filter', policy: '#(filterPolicy)' }
    * def mask = call read('classpath:iomete/helpers/security/create-policy.feature') { kind: 'mask', policy: '#(maskPolicy)' }

  Scenario: an UPDATE changes only the user's rows, a masked column is not overwritten, and a copy keeps the mask
    Both policies are waited for before the first write: an UPDATE that ran before the filter
    arrived would change every row.
    * def amerEmails = amer.map(c => c.email)
    * def readStmt = 'SELECT id, email FROM ' + target + ' ORDER BY id'
    * def bothApply = function(r){ if (r.status != 'COMPLETED' || r.resultData == null) return false; var v = r.resultData.values; if (v.length != amerEmails.length * 2) return false; for (var i = 1; i < v.length; i += 2) { if (amerEmails.indexOf(v[i]) >= 0) return false } return true }
    * def seen = call read('classpath:iomete/helpers/query/run-query-v2-as.feature') { userToken: '#(userToken)', computeName: '#(computeName)', statement: '#(readStmt)', predicate: '#(bothApply)', attempts: 15 }
    * assert bothApply(seen)

    # the user's UPDATE touches only the AMER rows
    * def updated = runAsUser("UPDATE " + target + " SET tier = 'karate'")
    * match updated.status == 'COMPLETED'
    * def tiers = runQuery('SELECT id, tier FROM ' + target + ' ORDER BY id').values
    * def expectTiers = function(){ var a = []; customers.forEach(function(c){ a.push(c.id, c.region == 'AMER' ? 'karate' : c.tier) }); return a }
    * match tiers == expectTiers()

    # the masked column cannot be written back; refused at submit from 4.1.0, a failed query before
    * def overwrite = runAsUser("UPDATE " + target + " SET email = 'nobody@karate.io'")
    * def refusedWith = overwrite.submitStatus != 200 ? overwrite.submitBody.errorMessage : (overwrite.status == 'FAILED' ? overwrite.queryResponse.errorMessage : null)
    * match refusedWith contains 'Masked fields [email] cannot be updated'
    * def emails = runQuery('SELECT email FROM ' + target + ' ORDER BY id').values
    * def realEmails = customers.map(c => c.email)
    * match emails == realEmails

    # a copy the user makes holds exactly what the user saw: the AMER rows, email masked
    * def copied = runAsUser('CREATE TABLE ' + copy + ' AS SELECT id, email FROM ' + target)
    * match copied.status == 'COMPLETED'
    * def copyRows = runQuery('SELECT id, email FROM ' + copy + ' ORDER BY id').values
    * match copyRows == seen.resultData.values
