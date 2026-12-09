@lock=security
Feature: MCP server - a plain user's tool calls follow the platform's policies

  The test users are plain users made per run, each signed in with its own login token. None of
  them holds a domain-granting admin role, because a Domain Manager holds every domain permission;
  only the log reader gets Read-Only Admin, which grants none. Each may use
  MCP through a domain role that carries Use MCP (`mcp/use`). The policy under test, in plain words:

  - Catalog search: a member of a domain whose roles give View Data Catalog finds the run's
    indexed table with `search_tables`. A member whose roles do not is refused with
    `denied.permission`, and the refusal does not repeat the platform's message, which names the
    caller. Every member gets View Data Catalog through the `default` role, so the refused user
    is in a domain of its own whose default role has it removed.
  - Log access: only an audit reader may read `spark_catalog.iomete_system_db.platform_event_logs`
    through `run_query`. A plain user is refused, and a user given Read-Only Admin reads it.
  - Masking: a user under a mask policy on `customers.email` reads a masked value through
    `run_query` and `sample_table`, while the admin still reads the clear text. The user reads
    `customers` through an allow policy of its own, since an install can narrow the default one.

  Ranger policies apply only to this run's test users, never to everyone, since other features
  read the same tables. Grants reach MCP after up to about 20 s plus its identity cache, and
  Ranger policies after about 10 s, so each check retries a bounded number of times.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.0.0')) { karate.log('MCP ships from 4.0.0, skipping on ' + platformVersion); karate.abort() }
    * if (!mcpServerEnabled) { karate.log('MCP is off on this environment, skipping'); karate.abort() }
    # the flag turns on the server and its /mcp route together, so a wrong answer here is a fault
    Given url mcpBaseUrl
    And path 'mcp', 'version'
    When method get
    Then status 200
    And match response.service == 'iom-mcp-server'
    * url baseUrl
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * def attempt = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)

    * def callTool = function(name, args, userToken){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: args, userToken: userToken, allowToolError: true }) }
    # a new grant reaches MCP late, so wait until the user may call a tool at all
    * def waitUntilUsable =
      """
      function(userToken) {
        var last = null;
        for (var i = 0; i < 60; i++) {
          last = callTool('whoami', {}, userToken);
          if (!last.result.isError) return;
          java.lang.Thread.sleep(2000);
        }
        karate.fail('the test user still cannot use MCP after 2 minutes: ' + redact(JSON.stringify(last.structuredContent)));
      }
      """
    # follows a submitted query to its end as the user. Returns { failed, body } for a tool error
    # or a failed query, { failed: false, rows } otherwise
    * def followQuery =
      """
      function(userToken, queryId) {
        for (var i = 0; i < 90; i++) {
          var status = callTool('get_query_status', { domain: domain, query_id: queryId }, userToken);
          if (status.result.isError) return { failed: true, body: status.structuredContent };
          var state = status.structuredContent.query_status.status;
          if (state == 'COMPLETED') {
            var page = callTool('get_query_result', { domain: domain, query_id: queryId, limit: 20 }, userToken);
            if (page.result.isError) return { failed: true, body: page.structuredContent };
            return { failed: false, rows: page.structuredContent.value.query_result.rows };
          }
          if (['PENDING', 'SUBMITTED', 'RUNNING'].indexOf(state) < 0) return { failed: true, body: status.structuredContent };
          java.lang.Thread.sleep(2000);
        }
        return { failed: true, body: 'query ' + queryId + ' did not finish in 3 minutes' };
      }
      """
    # runs a statement through run_query as the user and follows it to its end, same result shape
    * def runAs =
      """
      function(userToken, computeName, sql) {
        var first = callTool('run_query', { domain: domain, compute_cluster: computeName, sql: sql, inline_row_limit: 20 }, userToken);
        if (first.result.isError) return { failed: true, body: first.structuredContent };
        var query = first.structuredContent.value;
        if (query.query_status == 'COMPLETED') return { failed: false, rows: query.query_result.rows };
        return followQuery(userToken, query.query_id);
      }
      """
    # retries fn until done(result) holds, about every 2 s, and returns the last result
    * def retryUntil = function(fn, done, attempts){ var r = null; for (var i = 0; i < attempts; i++) { r = fn(); if (done(r)) return r; java.lang.Thread.sleep(2000) } return r }

    # what a scenario created, filled in before each create so the teardown removes exactly that
    * def created = { policies: [], roles: [], computeGrants: [], members: [], domains: [], users: [] }
    * def createRole =
      """
      function(roleDomain, roleName) {
        created.roles.push({ domain: roleDomain, name: roleName });
        var res = null;
        for (var i = 0; i < 15; i++) {
          res = karate.http(baseUrl + '/api/v1/domains/' + roleDomain + '/roles').headers(adminHeaders)
            .post({ name: roleName, description: 'karate MCP policy checks: may use MCP', permissions: [ { service: 'mcp', actions: [ { action: 'use' } ] } ] });
          // the admin's view of a domain created seconds ago is cached, which answers 403 for a while
          if (res.status != 403) break;
          java.lang.Thread.sleep(2000);
        }
        if (res.status != 200 && res.status != 201) karate.fail('creating role ' + roleName + ' in ' + roleDomain + ' answered HTTP ' + res.status + ': ' + karate.toString(res.body));
      }
      """
    # every step runs, and one failure fails the run, so a leftover is never silent
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        var step = function(label, fn) { try { fn(); } catch (e) { errors.push(label + ': ' + e); } };
        created.policies.forEach(function(p) {
          step('policy ' + p.name, function() { karate.call('classpath:iomete/helpers/security/delete-policy.feature', { kind: p.kind, name: p.name }); });
        });
        created.roles.forEach(function(r) {
          step('role ' + r.name, function() {
            var res = karate.http(baseUrl + '/api/v1/domains/' + r.domain + '/roles/' + r.name).headers(adminHeaders).delete();
            if (res.status != 200 && res.status != 204 && res.status != 404) throw 'HTTP ' + res.status;
          });
        });
        // deleting a user does not remove its bundle grants
        created.computeGrants.forEach(function(g) {
          step('compute grant ' + g.username, function() { karate.call('classpath:iomete/helpers/user/revoke-bundle-grants.feature', { username: g.username, computeName: g.computeName }); });
        });
        created.members.forEach(function(username) {
          step('membership ' + username, function() {
            var domains = karate.http(baseUrl + '/api/v1/admin/domains').headers(adminHeaders).get();
            if (domains.status != 200) throw 'listing domains answered HTTP ' + domains.status;
            var record = domains.body.find(function(d) { return d.name == domain; });
            var membersPath = baseUrl + '/api/v1/admin/domains/' + record.id + '/members';
            var list = karate.http(membersPath + '?size=100').headers(adminHeaders).get();
            if (list.status != 200) throw 'listing members answered HTTP ' + list.status;
            list.body.items.filter(function(m) { return m.identity.value == username; }).forEach(function(m) {
              var res = karate.http(membersPath + '/' + m.id).headers(adminHeaders).delete();
              if (res.status != 204 && res.status != 404) throw 'HTTP ' + res.status;
            });
          });
        });
        // a domain of a scenario's own goes with its members and roles
        created.domains.forEach(function(id) {
          step('domain ' + id, function() {
            var result = karate.call('classpath:iomete/helpers/domain/delete-domain.feature', { domain: id });
            if (result.failed && result.failed.length > 0) throw result.failed.join('; ');
          });
        });
        created.users.forEach(function(username) {
          step('user ' + username, function() { karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: username }); });
        });
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

  Scenario: catalog search finds the indexed table for a user with View Data Catalog and refuses one without it
    The refused user is in a domain made per attempt (a deleted domain keeps its id), whose default
    role loses View Data Catalog, and holds only Use MCP there. Needs 4.1.0, the first release that
    answers the platform's 403 as `denied.permission` without its text, and a data catalog (501 skips).
    * if (!platformAtLeast('4.1.0')) { karate.log('denied.permission for a platform 403 ships in 4.1.0, skipping on ' + platformVersion); karate.abort() }
    Given path 'api/v2/domains/' + domain + '/data-catalog/enabled'
    When method get
    * if (responseStatus == 501) { karate.log('data catalog is not enabled on this environment, skipping'); karate.abort() }
    Then status 204
    * def indexed = karate.callSingle('classpath:iomete/tests/catalog/setup/indexed-table.feature', { domain: domain })

    * def allowedUser = 'karate-mcpp-cat-ok-' + runId
    * def deniedUser = 'karate-mcpp-cat-no-' + runId
    * def allowedRole = 'karate-mcpp-cat-' + runId + '-' + attempt
    * def searchDomain = 'karate-mcpp-' + runId + '-' + attempt
    * def deniedRole = 'karate-mcpp-use-' + attempt
    * eval created.users.push(allowedUser, deniedUser); created.members.push(allowedUser)

    # the allowed user: a member of the run's domain (the default role gives View Data Catalog) with Use MCP
    * createRole(domain, allowedRole)
    * def allowed = call read('classpath:iomete/tests/mcp/setup/policy-user.feature') { username: '#(allowedUser)', domain: '#(domain)', role: '#(allowedRole)' }

    # the refused user's domain. The admin joins it: only members may change its roles
    * eval created.domains.push(searchDomain)
    * karate.call('classpath:iomete/helpers/domain/create-domain.feature', { domainId: searchDomain })
    # createRole's karate.http left its URL on this scenario's request
    Given url baseUrl
    And path 'api/v1/user'
    When method get
    Then status 200
    * def me = response.username
    Given path 'api/v1/admin/domains', searchDomain, 'members'
    And request [ { type: 'USER', value: '#(me)' } ]
    When method post
    Then status 204

    # View Data Catalog comes off this domain's default role only, never the run's
    * configure retry = { count: 15, interval: 2000 }
    Given path 'api/v1/domains', searchDomain, 'roles', 'default'
    And retry until responseStatus != 403
    When method get
    Then status 200
    * def withoutCatalogView = function(p){ return p.service != 'data_catalog' ? p : { service: p.service, actions: p.actions.filter(a => a.action != 'view') } }
    * def trimmed = response.permissions.map(withoutCatalogView).filter(p => p.actions.length > 0)
    Given path 'api/v1/domains', searchDomain, 'roles', 'default'
    And request { description: '#(response.description)', permissions: '#(trimmed)' }
    When method patch
    Then status 200
    Given path 'api/v1/domains', searchDomain, 'roles', 'default'
    When method get
    Then status 200
    * def catalogViews = response.permissions.filter(p => p.service == 'data_catalog' && p.actions.some(a => a.action == 'view'))
    * match catalogViews == []

    * createRole(searchDomain, deniedRole)
    * def denied = call read('classpath:iomete/tests/mcp/setup/policy-user.feature') { username: '#(deniedUser)', domain: '#(searchDomain)', role: '#(deniedRole)' }

    * waitUntilUsable(allowed.userToken)
    * waitUntilUsable(denied.userToken)

    # the search index picks up a sync with a delay, so an empty answer is retried, never passed
    * def searchArgs = { domain: '#(domain)', query: '#(indexed.tableName)', catalog: '#(indexed.catalogName)', namespace: '#(indexed.database)' }
    * def found = function(r){ return !r.result.isError && r.structuredContent.results.some(t => t.name == indexed.tableName) }
    * def allowedSearch = retryUntil(() => callTool('search_tables', searchArgs, allowed.userToken), found, 90)
    * match allowedSearch.result.isError == '#notpresent'
    * match allowedSearch.structuredContent.results contains deep { catalog: '#(indexed.catalogName)', namespace: '#(indexed.database)', name: '#(indexed.tableName)' }

    # a role change reaches iom-identity's permission cache late. A Use MCP refusal names mcp/use, so it never counts
    * def deniedArgs = { domain: '#(searchDomain)', query: '#(indexed.tableName)' }
    * def refusedForCatalog = function(r){ return r.result.isError && r.structuredContent.code == 'denied.permission' && r.structuredContent.details.required_permission == 'data_catalog/view' }
    * def deniedSearch = retryUntil(() => callTool('search_tables', deniedArgs, denied.userToken), refusedForCatalog, 60)
    * match deniedSearch.result.isError == true
    * match deniedSearch.structuredContent contains { code: 'denied.permission', denied: true }
    * match deniedSearch.structuredContent.details.required_permission == 'data_catalog/view'
    # the platform's own 403 text names the caller and its token, so none of it may come back
    * def deniedText = JSON.stringify(deniedSearch.structuredContent)
    * assert deniedText.indexOf('Authorization failed') < 0
    * assert deniedText.indexOf(deniedUser) < 0
    * assert deniedText.indexOf(denied.email) < 0
    * assert deniedText.indexOf(denied.userToken) < 0

  Scenario: only an audit reader reads the platform event log table, a plain user is refused
    The platform closes its own tables in iomete_system_db to everyone but audit readers (Read-Only
    Admin or Data Security and Audit Manager), above any stored policy, so no deny policy is needed.
    Creates the table where it is missing, as the docs ask an admin to, so it takes the
    platform-changes gate.
    * if (!platformAtLeast('4.2.0')) { karate.log('platform ' + platformVersion + ' leaves the platform event log table to stored policies, skipping'); karate.abort() }
    * if (!platformChangesAllowed()) { karate.log('IOMETE_ALLOW_PLATFORM_CHANGES is not true, skipping: the scenario creates the platform event log table where it is missing'); karate.abort() }
    * def compute = karate.callSingle('classpath:iomete/tests/data-security/setup/security-compute.feature', { domain: domain })
    # with sqlEditorV2 off MCP submits through the v1 SQL API, which only reaches a compute on the local plane
    * if (isRemotePlane(compute.computeDataPlane)) { karate.log('the security compute is on a remote plane, skipping'); karate.abort() }
    * def computeName = compute.computeName
    * karate.call('classpath:iomete/helpers/audit/create-platform-event-logs-table.feature', { domain: domain, computeName: computeName, computeDataPlane: compute.computeDataPlane })
    * def logTable = 'spark_catalog.iomete_system_db.platform_event_logs'

    * def readerUser = 'karate-mcpp-log-ok-' + runId
    * def blockedUser = 'karate-mcpp-log-no-' + runId
    * def role = 'karate-mcpp-log-' + runId + '-' + attempt
    * eval created.users.push(readerUser, blockedUser); created.members.push(readerUser, blockedUser)
    * eval created.computeGrants.push({ username: readerUser, computeName: computeName }, { username: blockedUser, computeName: computeName })

    * createRole(domain, role)
    * def reader = call read('classpath:iomete/tests/mcp/setup/policy-user.feature') { username: '#(readerUser)', domain: '#(domain)', role: '#(role)', computeName: '#(computeName)' }
    * def blocked = call read('classpath:iomete/tests/mcp/setup/policy-user.feature') { username: '#(blockedUser)', domain: '#(domain)', role: '#(role)', computeName: '#(computeName)' }
    # Read-Only Admin holds no domain permission, so the reader's MCP access still comes from the domain role
    * def granted = call read('classpath:iomete/helpers/user/add-roles.feature') { username: '#(readerUser)', roles: ['READ_ONLY_ADMIN'] }

    * waitUntilUsable(reader.userToken)
    * waitUntilUsable(blocked.userToken)
    * def sql = 'SELECT count(*) AS n FROM ' + logTable

    # the audit reader reads the table once the role reaches the compute's Ranger plugin, which takes longer than a grant
    # a compute grant can arrive after whoami already works
    * def readerRun = retryUntil(() => runAs(reader.userToken, computeName, sql), r => !r.failed, 40)
    * if (readerRun.failed) karate.fail('run_query as ' + readerUser + ' failed: ' + redact(JSON.stringify(readerRun.body)))
    * match readerRun.rows == '#[1]'

    # the plain user is refused by the platform's own policy
    * def refused = function(r){ return r.failed && JSON.stringify(r.body).indexOf('Permission denied') >= 0 }
    * def blockedRead = retryUntil(() => runAs(blocked.userToken, computeName, sql), refused, 15)
    * if (!blockedRead.failed) karate.fail('run_query as ' + blockedUser + ' read the log table without an audit role: ' + JSON.stringify(blockedRead.rows))
    * def blockedText = JSON.stringify(blockedRead.body)
    * match blockedText contains 'Permission denied'
    * match blockedText contains 'platform_event_logs'

  Scenario: a masked column reads masked through run_query and sample_table, and clear for the admin
    * def sec = karate.callSingle('classpath:iomete/tests/data-security/setup/security-db.feature', { domain: domain })
    * def compute = karate.callSingle('classpath:iomete/tests/data-security/setup/security-compute.feature', { domain: domain })
    * if (isRemotePlane(compute.computeDataPlane)) { karate.log('the security compute is on a remote plane, skipping'); karate.abort() }
    * def computeName = sec.computeName
    * def database = sec.database
    * def clearEmails = sec.customers.map(c => c.email)

    * def maskedUser = 'karate-mcpp-mask-' + runId
    * def role = 'karate-mcpp-mask-' + runId + '-' + attempt
    * def policyName = 'karate-mcpp-mask-email-' + runId
    * def allowName = 'karate-mcpp-mask-read-' + runId
    * eval created.users.push(maskedUser); created.members.push(maskedUser)
    * eval created.computeGrants.push({ username: maskedUser, computeName: computeName })
    * eval created.policies.push({ kind: 'mask', name: policyName })
    * eval created.policies.push({ kind: 'access', name: allowName })

    * createRole(domain, role)
    * def masked = call read('classpath:iomete/tests/mcp/setup/policy-user.feature') { username: '#(maskedUser)', domain: '#(domain)', role: '#(role)', computeName: '#(computeName)' }
    # a mask only changes what a reader sees, so the user needs SELECT of its own: an install can
    # remove or narrow the platform's default policy that lets every user read spark_catalog.*
    * def allowPolicy =
      """
      {
        name: '#(allowName)',
        description: 'iomete-api-testing-suite: one MCP test user reads customers, so its mask can be checked',
        resources: [ { databases: ['#(database)'], tables: ['customers'], columns: ['*'] } ],
        allowPolicyItems: [ { users: ['#(maskedUser)'], accesses: ['SELECT'] } ]
      }
      """
    * def allow = call read('classpath:iomete/helpers/security/create-policy.feature') { kind: 'access', policy: '#(allowPolicy)' }
    * def maskPolicy =
      """
      {
        name: '#(policyName)',
        description: 'iomete-api-testing-suite: hash-mask customers.email for one test user',
        resources: [ { database: '#(database)', table: 'customers', column: 'email' } ],
        dataMaskPolicyItems: [ { dataMaskType: 'MASK_HASH', users: ['#(maskedUser)'] } ]
      }
      """
    * def policy = call read('classpath:iomete/helpers/security/create-policy.feature') { kind: 'mask', policy: '#(maskPolicy)' }
    * waitUntilUsable(masked.userToken)

    * def sql = 'SELECT id, email FROM ' + database + '.customers ORDER BY id'
    # the admin, whom the policy does not name, still reads the clear text
    * def adminRead = runAs(null, computeName, sql)
    * if (adminRead.failed) karate.fail('run_query as the admin failed: ' + redact(JSON.stringify(adminRead.body)))
    * match adminRead.rows[*].email == clearEmails

    # Ranger pulls a new policy about 10 s later, so read until no clear email comes back
    * def maskedRows = function(rows){ return rows.length == clearEmails.length && rows.every(r => clearEmails.indexOf(r.email) < 0) }
    * def maskedRead = retryUntil(() => runAs(masked.userToken, computeName, sql), r => !r.failed && maskedRows(r.rows), 15)
    * if (maskedRead.failed) karate.fail('run_query as ' + maskedUser + ' failed: ' + redact(JSON.stringify(maskedRead.body)))
    * match maskedRead.rows.length == clearEmails.length
    * match each maskedRead.rows contains { email: '#string' }
    * match maskedRead.rows.filter(r => clearEmails.indexOf(r.email) >= 0) == []

    # sample_table submits its own SELECT, under the same policy. A sample still running answers
    # with its query_id and no rows, so that query is followed, never submitted again
    * def catalog = database.split('.')[0]
    * def namespace = database.split('.')[1]
    * def sampleArgs = { domain: '#(domain)', compute_cluster: '#(computeName)', catalog: '#(catalog)', namespace: '#(namespace)', table: 'customers', row_limit: 20 }
    * def sample = callTool('sample_table', sampleArgs, masked.userToken)
    * if (sample.result.isError) karate.fail('sample_table as ' + maskedUser + ' failed: ' + redact(JSON.stringify(sample.structuredContent)))
    * def sampleValue = sample.structuredContent.value
    * def sampleRead = sampleValue.sample_data != null ? { failed: false, rows: sampleValue.sample_data.rows } : followQuery(masked.userToken, sampleValue.query_id)
    * if (sampleRead.failed) karate.fail('the sample query as ' + maskedUser + ' failed: ' + redact(JSON.stringify(sampleRead.body)))
    * def sampleRows = sampleRead.rows
    * match sampleRows.length == clearEmails.length
    * match each sampleRows contains { email: '#string' }
    * match sampleRows.filter(r => clearEmails.indexOf(r.email) >= 0) == []
