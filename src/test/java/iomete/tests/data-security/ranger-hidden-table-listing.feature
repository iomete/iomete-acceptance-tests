@lock=security
Feature: Data security — a table Ranger hides from a user stays out of the table listings

  When getTables on the shared schema server returns no row for a database, iom-sql falls back to
  SHOW TABLES on that server, which has no Ranger of its own. The fallback is filtered by the
  user's table access since the fix this feature guards; unfiltered, a database whose tables
  are all denied listed them anyway. The database here holds one denied table, because a
  visible table in the same database skips the fallback and would hide the leak.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.0.3-rc3')) { karate.log('the filtered table listing ships in 4.0.3-rc3: skipping on ' + platformVersion); karate.abort() }
    * if (!arrowFlightDbExplorerEnabled) { karate.log('ARROW_FLIGHT_FOR_DB_EXPLORER is off, V2 schema routes are not served here, skipping'); karate.abort() }
    # onboarded query-user + warm security compute + seeded security database
    * def ctx = karate.callSingle('classpath:iomete/tests/data-security/setup/security-user.feature', { domain: domain })
    * def user = ctx.user
    * def userToken = ctx.userToken
    * def computeName = ctx.computeName
    * def catalogName = ctx.database.split('.')[0]
    * def visibleDb = ctx.database.split('.')[1]
    * def hiddenDb = 'karate_ranger_hidden_' + runId
    * def hiddenTable = 'hidden_t'
    * def hiddenFull = catalogName + '.' + hiddenDb
    * def schemaPath = 'api/v2/domains/' + domain + '/sql/schema'
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * def userHeaders = { 'X-API-Token': '#(userToken)', Authorization: '#("Bearer " + userToken)' }
    * def callTool = function(name, args){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: args, userToken: userToken }).structuredContent }
    * def runQuery = function(statement){ return karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { computeName: computeName, statement: statement }).result }

  Scenario: tables the user may not see are absent from the V2 listing and list_tables
    The database's only table is denied to the user, so the schema server's SHOW TABLES
    fallback is the path under test; the seeded database is the positive control. The admin
    access check first shows the catalog service denies SELECT through this policy, since
    Ranger's lag varies; only then is the V2 listing retried. With the leak it never empties.
    The schema server lists a database to a user only when its policies allow the user something
    in it, so a user allowed nothing there gets 404, the answer for a missing database; a user
    allowed another object there gets 200 without the table. The leak is a 200 that lists it.
    # teardown first, so a failed step leaves nothing: policy, table, database, as admin
    * def policyName = 'karate-deny-hidden-table-' + runId
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        var steps = [
          function(){ karate.call('classpath:iomete/helpers/security/delete-policy.feature', { kind: 'access', name: policyName }) },
          function(){ runQuery('DROP TABLE IF EXISTS ' + hiddenFull + '.' + hiddenTable + ' PURGE') },
          function(){ runQuery('DROP DATABASE IF EXISTS ' + hiddenFull) }
        ];
        for (var i = 0; i < steps.length; i++) {
          try { steps[i](); } catch (e) { errors.push(String(e)); }
        }
        if (errors.length > 0) karate.fail('teardown failed:\n' + errors.join('\n'));
      }
      """

    # ===== Arrange (admin): a database whose only table is denied to the user =====
    * runQuery('CREATE DATABASE IF NOT EXISTS ' + hiddenFull)
    * runQuery('CREATE TABLE IF NOT EXISTS ' + hiddenFull + '.' + hiddenTable + ' (id INT)')
    * def deny = call read('classpath:iomete/tests/data-security/setup/policies/deny-hidden-table-policy.feature') { user: '#(user)', database: '#(hiddenFull)', table: '#(hiddenTable)' }
    * match deny.policyName == policyName

    # ===== The deny is loaded: the catalog service the listing guard asks refuses SELECT through this policy =====
    * def selectOf = function(r){ return r.actions.find(a => a.action == 'select') }
    * def deniedByPolicy = function(r){ var s = selectOf(r); return s != null && s.allowed == false && s.policy != null && s.policy.id == deny.policyId }
    * configure retry = { count: 15, interval: 5000 }
    Given path 'api/v1/admin/data-security/users', user, 'access'
    And params { catalog: '#(catalogName)', database: '#(hiddenDb)', table: '#(hiddenTable)' }
    And retry until responseStatus == 200 && deniedByPolicy(response)
    When method get
    Then status 200
    * def fresh = { forceRefresh: true }
    * configure retry = { count: 10, interval: 3000 }

    # ===== Admin sees the table, so an empty answer for the user is the policy's doing =====
    Given path schemaPath, 'catalogs', catalogName, 'namespaces', hiddenDb, 'tables'
    And params fresh
    And retry until responseStatus == 200 && response.map(t => t.name).includes(hiddenTable)
    When method get
    Then status 200

    # ===== The user's V2 listing of the hidden database no longer has it (after the deny is active) =====
    * configure headers = userHeaders
    * configure retry = { count: 40, interval: 3000 }
    Given path schemaPath, 'catalogs', catalogName, 'namespaces', hiddenDb, 'tables'
    And params fresh
    And retry until responseStatus == 404 || (responseStatus == 200 && !response.map(t => t.name).includes(hiddenTable))
    When method get
    * assert responseStatus == 200 || responseStatus == 404
    * def hiddenListing = responseStatus == 200 ? response.map(t => t.name) : []
    * match hiddenListing !contains hiddenTable

    # ===== Positive control: the same user still lists the seeded database's tables =====
    Given path schemaPath, 'catalogs', catalogName, 'namespaces', visibleDb, 'tables'
    And params fresh
    When method get
    Then status 200
    And match response.map(t => t.name) contains 'customers'

    # ===== MCP list_tables, as the user, shows the same =====
    * def mcpOn = mcpServerEnabled
    * if (!mcpOn) karate.log('MCP is off on this environment, skipping the list_tables checks')
    # the hidden database answers error.not_found when the user may see nothing in it, as above
    * def hiddenCall = mcpOn ? karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: 'list_tables', args: { domain: domain, catalog: catalogName, namespace: hiddenDb, force_refresh: true }, userToken: userToken, allowToolError: true }) : null
    * def hiddenViaMcp = mcpOn ? hiddenCall.structuredContent : null
    * def hiddenMissingViaMcp = mcpOn && hiddenCall.result.isError == true && hiddenViaMcp != null && hiddenViaMcp.code == 'error.not_found'
    * if (mcpOn && hiddenCall.result.isError && !hiddenMissingViaMcp) karate.fail('list_tables failed on the hidden database: ' + redact(JSON.stringify(hiddenViaMcp)))
    * def visibleViaMcp = mcpOn ? callTool('list_tables', { domain: domain, catalog: catalogName, namespace: visibleDb, force_refresh: true }) : null
    * if (mcpOn) karate.log('list_tables hidden: ' + redact(JSON.stringify(hiddenViaMcp)))
    * if (mcpOn && !hiddenMissingViaMcp && JSON.stringify(hiddenViaMcp.tables).indexOf(hiddenTable) >= 0) karate.fail('list_tables showed the hidden table: ' + redact(JSON.stringify(hiddenViaMcp)))
    * if (mcpOn && JSON.stringify(visibleViaMcp.tables).indexOf('customers') < 0) karate.fail('list_tables lost the seeded table: ' + redact(JSON.stringify(visibleViaMcp)))
    * configure headers = adminHeaders
