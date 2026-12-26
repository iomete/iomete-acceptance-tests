@lock=api
Feature: Data catalog, a table and column description saved in the catalog is what every reader gets back

  An accepted description suggestion is saved through the data catalog's description routes. The
  feature saves a table and a column description on the run's indexed table
  (tests/catalog/setup/indexed-table.feature), then, from 4.2.0, two columns' descriptions in one
  bulk call, reads them back from the catalog and, where MCP is on, from `describe_table`, and
  checks that a member who may only view the catalog cannot change them. The table is shared with
  the other catalog features, so the teardown puts the original descriptions back. The feature
  skips itself where the catalog is switched off.

  Background:
    * url baseUrl
    * def catalogPath = 'api/v2/domains/' + domain + '/data-catalog'
    # 501 means the catalog is not wired up here and 204 means it is. Anything else is a real
    # failure and must not pass as a skip.
    Given path catalogPath + '/enabled'
    When method get
    * if (responseStatus == 501) karate.log('data catalog is not enabled on this environment, skipping')
    * if (responseStatus == 501) karate.abort()
    Then status 204
    * def indexed = karate.callSingle('classpath:iomete/tests/catalog/setup/indexed-table.feature', { domain: domain })
    * def tablePath = catalogPath + '/tables/' + indexed.tableId
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }

  Scenario: descriptions saved through the catalog read back from the catalog and MCP, a viewer cannot change them
    The viewer holds View Data Catalog through a role of its own, so it can only be refused where
    the domain's default role does not grant manage; a domain created before 4.1.0 may, and there
    the refusal is skipped, or fails in CI. Admin calls retry a 404 while another run's sync
    briefly marks the table deleted.

    * def column = 'label'
    * def otherColumn = 'id'
    * def tableNote = 'karate table description ' + runId
    * def columnNote = 'karate column description ' + runId
    # the bulk route is newer than the single-column one; older platforms keep the rest of the flow
    * def bulk = platformAtLeast('4.2.0')
    * if (!bulk) karate.log('platform ' + platformVersion + ' predates saving column descriptions in one call, skipping that part')
    # descriptions keyed by column name, so the notes and their checks cannot drift apart
    * def singleNotes = ({ [column]: columnNote })
    * def bulkNotes = ({ [column]: 'karate bulk ' + column + ' description ' + runId, [otherColumn]: 'karate bulk ' + otherColumn + ' description ' + runId })
    * def expected = bulk ? bulkNotes : singleNotes
    * def viewerUser = 'karate-desc-viewer-' + runId
    * def viewerRole = 'karate-desc-view-' + runId
    * def columnOf = function(t, name){ return t.columns.find(c => c.name == (name || column)) }
    * configure retry = { count: 12, interval: 5000 }

    Given path tablePath
    And retry until responseStatus == 200
    When method get
    Then status 200
    * def original = { table: '#(response.description)', column: '#(columnOf(response).description)', otherColumn: '#(columnOf(response, otherColumn).description)' }

    * def changed = { descriptions: false, role: false, user: false }
    * configure afterScenario =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var errors = [];
        var step = function(label, fn) { try { fn(); } catch (e) { errors.push(label + ': ' + e); } };
        var put = function(path, value) {
          var res = null;
          for (var i = 0; i < 12; i++) {
            res = karate.http(baseUrl + '/' + path).headers(adminHeaders).put({ value: value });
            if (res.status != 404) break;
            java.lang.Thread.sleep(5000);
          }
          if (res.status != 204) throw 'HTTP ' + res.status;
        };
        if (changed.descriptions) {
          step('table description', function() { put(tablePath + '/description', original.table || ''); });
          step('column description', function() { put(tablePath + '/columns/' + column + '/description', original.column || ''); });
          if (bulk) step('column description ' + otherColumn, function() { put(tablePath + '/columns/' + otherColumn + '/description', original.otherColumn || ''); });
        }
        if (changed.role) {
          step('role ' + viewerRole, function() {
            var res = karate.http(baseUrl + '/api/v1/domains/' + domain + '/roles/' + viewerRole).headers(adminHeaders).delete();
            if (res.status != 200 && res.status != 204 && res.status != 404) throw 'HTTP ' + res.status;
          });
        }
        if (changed.user) {
          step('membership ' + viewerUser, function() { karate.call('classpath:iomete/helpers/domain/remove-domain-member.feature', { username: viewerUser }); });
          step('user ' + viewerUser, function() { karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: viewerUser }); });
        }
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

    * eval changed.descriptions = true
    Given path tablePath + '/description'
    And request { value: '#(tableNote)' }
    And retry until responseStatus != 404
    When method put
    Then status 204
    Given path tablePath + '/columns/' + column + '/description'
    And request { value: '#(columnNote)' }
    And retry until responseStatus != 404
    When method put
    Then status 204

    * def saved = function(t, want){ return t.description == tableNote && Object.keys(want).every(n => columnOf(t, n).description == want[n]) }
    Given path tablePath
    And retry until responseStatus == 200 && saved(response, singleNotes)
    When method get
    Then status 200

    # one call saves both listed columns, overwriting the one the single-column route just saved
    * def bulkBody = ({ columns: Object.keys(bulkNotes).map(n => ({ name: n, description: bulkNotes[n] })) })
    * def saveInOneCall = function(){ var res = null; for (var i = 0; i < 12; i++) { res = karate.http(baseUrl + '/' + tablePath + '/columns/descriptions/bulk').headers(adminHeaders).post(bulkBody); if (res.status != 404) break; java.lang.Thread.sleep(5000) } return res }
    * def bulkSave = bulk ? saveInOneCall() : null
    * if (bulk && bulkSave.status != 204) karate.fail('saving column descriptions in one call answered HTTP ' + bulkSave.status + ': ' + redact(karate.toString(bulkSave.body)))
    # karate.http leaves its URL on the scenario's request
    * url baseUrl

    Given path tablePath
    And retry until responseStatus == 200 && saved(response, expected)
    When method get
    Then status 200

    # MCP reads the catalog's current descriptions, not the ones of the last sync
    * def describeArgs = { domain: '#(domain)', catalog: '#(indexed.catalogName)', namespace: '#(indexed.database)', table: '#(indexed.tableName)' }
    * def describe = function(){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: 'describe_table', args: describeArgs, allowToolError: true }) }
    * def describedSaved = function(r){ return !r.result.isError && saved(r.structuredContent, expected) }
    * def describeUntilSaved = function(){ var r = describe(); for (var i = 0; i < 12 && !describedSaved(r); i++) { java.lang.Thread.sleep(5000); r = describe() } return r }
    * def described = mcpServerEnabled ? describeUntilSaved() : null
    * if (!mcpServerEnabled) karate.log('MCP is off on this environment, skipping the describe_table read')
    * if (mcpServerEnabled && !describedSaved(described)) karate.fail('describe_table did not return the saved descriptions: ' + redact(JSON.stringify(described.structuredContent)))

    # a member who may only view the catalog: its own role, never a change to the shared default role
    Given path 'api/v1/domains', domain, 'roles', 'default'
    And retry until responseStatus != 403
    When method get
    Then assert responseStatus == 200 || responseStatus == 404
    * def defaultRoleManages = responseStatus == 200 && response.permissions.some(p => p.service == 'data_catalog' && p.actions.some(a => a.action == 'manage'))
    * def inCi = java.lang.System.getenv('GITHUB_ACTIONS') == 'true'
    * if (defaultRoleManages) { var reason = 'the default role of domain ' + domain + ' grants data_catalog/manage to every member, so no member can be refused'; if (inCi) karate.fail(reason); karate.log(reason + ', skipping the refusal'); karate.abort() }

    # 409: a killed attempt under the same run id left the role behind
    * eval changed.role = true
    Given path 'api/v1/domains', domain, 'roles'
    And request { name: '#(viewerRole)', description: 'karate catalog descriptions: may view the data catalog', permissions: [ { service: 'data_catalog', actions: [ { action: 'view' } ] } ] }
    And retry until responseStatus != 403
    When method post
    Then assert responseStatus == 200 || responseStatus == 201 || responseStatus == 409
    * eval changed.user = true
    * def viewer = call read('classpath:iomete/tests/mcp/setup/policy-user.feature') { username: '#(viewerUser)', domain: '#(domain)', role: '#(viewerRole)' }

    # the role reaches iom-identity's permission cache late, so the viewer first reads the table
    * configure headers = { Authorization: '#("Bearer " + viewer.userToken)' }
    * configure retry = { count: 30, interval: 2000 }
    Given path tablePath
    And retry until responseStatus != 403 && responseStatus != 404
    When method get
    Then status 200
    And match response.description == tableNote

    Given path tablePath + '/description'
    And request { value: 'changed by a viewer' }
    When method put
    Then status 403
    Given path tablePath + '/columns/' + column + '/description'
    And request { value: 'changed by a viewer' }
    When method put
    Then status 403
    * def viewerBulk = bulk ? karate.http(baseUrl + '/' + tablePath + '/columns/descriptions/bulk').headers({ Authorization: 'Bearer ' + viewer.userToken }).post({ columns: [ { name: column, description: 'changed by a viewer' } ] }) : null
    * if (bulk && viewerBulk.status != 403) karate.fail('a viewer saving column descriptions in one call got HTTP ' + viewerBulk.status + ', not 403: ' + redact(karate.toString(viewerBulk.body)))
    * url baseUrl

    * configure headers = adminHeaders
    * configure retry = { count: 12, interval: 5000 }
    Given path tablePath
    And retry until responseStatus != 404
    When method get
    Then status 200
    And assert saved(response, expected)
