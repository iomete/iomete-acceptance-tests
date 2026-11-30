@lock=stream
Feature: Model Gateway chat audit, every chat from an identified caller leaves one row in platform_event_logs

  The gateway hands one row to the platform's event stream for each chat request from a caller it
  identified, however it ended, and the stream appends it to
  spark_catalog.iomete_system_db.platform_event_logs. A request with no credential has no row.
  A row is found by its request id, which is the response's `x-iomete-request-id`.

  The suite has no working provider key, so an answered chat (decision allow, token counts) is
  not covered here; it stays in iom-ai-services' tests.

  An install that does not run the gateway's audit sink (`services.aiServices.platformAudit.enabled`
  and `features.internalEventStream.enabled`) fails this feature after the wait, it does not skip.

  Like connections.feature, it lists the fixed provider model `karate-model`, which no run can
  delete, so it only runs where the install allows platform changes, on 4.2.0 and later, where the audit rows first ship, and where
  the AI services are enabled.

  Background:
    * if (!platformAtLeast('4.2.0')) karate.log('platform ' + platformVersion + ' predates the Model Gateway audit rows, skipping')
    * if (!platformAtLeast('4.2.0')) karate.abort()
    * if (!platformChangesAllowed()) karate.abort()
    * url baseUrl
    * if (!aiServicesEnabled()) karate.log('AI services are not enabled on this target, skipping')
    * if (!aiServicesEnabled()) karate.abort()

    * def compute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    * if (isRemotePlane(compute.computeDataPlane)) karate.log('shared compute is on a remote data plane, reading platform_event_logs there is not verified yet, skipping')
    * if (isRemotePlane(compute.computeDataPlane)) karate.abort()
    # nothing creates the table, and the gateway's rows are lost until it exists
    * karate.callSingle('classpath:iomete/tests/ai/model-gateway/setup/platform-event-logs-table.feature', { domain: domain })

    * def chatPath = 'llm-gateway/v1/chat/completions'
    * def connectionsPath = 'llm-gateway/v1/admin/connections'
    * def providerModelsPath = 'llm-gateway/v1/admin/provider-models'
    * def keysPath = 'llm-gateway/v1/admin/provider-keys'
    # named per attempt as well as per run: rows of an earlier attempt stay in the table, and the
    # gateway remembers a missing or disabled name for 5 seconds
    * def attempt = (Java.type('java.util.UUID').randomUUID() + '').replace(/-/g, '').substring(0, 6)
    * def connName = 'karate-caud-conn-' + runId + '-' + attempt
    * def offModelConnName = 'karate-caud-moff-' + runId + '-' + attempt
    * def offConnName = 'karate-caud-coff-' + runId + '-' + attempt
    * def keyName = 'karate-caud-key-' + runId + '-' + attempt
    # fake: the provider has to refuse it
    * def keyValue = 'karate-caud-key-value-' + runId + '-' + attempt
    # fixed: provider models cannot be deleted
    * def providerModel = 'karate-model'
    # a unique text in every prompt: no payload may hold it
    * def marker = 'karate-caud-prompt-marker-' + runId + '-' + attempt
    * def chatBody = function(model) { return { model: model, messages: [{ role: 'user', content: marker }] }; }
    * def responseHeader = function(name) { var all = karate.get('responseHeaders'); for (var k in all) { if (k.toLowerCase() == name.toLowerCase()) return all[k][0]; } return null; }
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    # karate.match reports a mismatch instead of throwing, so a conditional match is checked here
    * def check = function(r) { if (!r.pass) karate.fail(r.message); }
    * def providerBusyReply = function(status, body) { return providerBusy(status) && !(body && body.error && body.error.type == 'iomete_gateway_error'); }

    * def teardown =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var failures = [];
        var steps = [
          { feature: 'classpath:iomete/helpers/ai/delete-connection.feature', args: { name: connName }, what: 'connection' },
          { feature: 'classpath:iomete/helpers/ai/delete-connection.feature', args: { name: offModelConnName }, what: 'connection with a disabled model' },
          { feature: 'classpath:iomete/helpers/ai/delete-connection.feature', args: { name: offConnName }, what: 'disabled connection' },
          { feature: 'classpath:iomete/helpers/ai/delete-provider-key.feature', args: { key: keyName }, what: 'provider key' }
        ];
        steps.forEach(function(step) {
          try {
            karate.call(step.feature, step.args);
          } catch (e) {
            karate.log(step.what + ' teardown failed:', redact('' + e));
            failures.push(step.what + ': ' + e);
          }
        });
        if (failures.length > 0) throw 'teardown failed: ' + failures.join('; ');
      }
      """
    * configure afterScenario = teardown

  Scenario: a refused key, a disabled model and a disabled connection each leave a row, a chat with no credential none
    Rows carry the admin as user, an action `model_gateway_chat:<endpoint>` (`unknown` when refused
    before the endpoint resolved), `decision` and no prompt or credential. Rows arrive in batches, so it waits up to 5 minutes,
    and fails, never skips.
    Given path 'api/v1/user'
    When method get
    Then status 200
    * def adminId = response.id

    Given path keysPath
    And request { key: '#(keyName)', value: '#(keyValue)' }
    When method post
    Then status 201

    # 201, or 409 once any run listed it (there is no delete)
    Given path providerModelsPath
    And request { provider: 'openai', model: '#(providerModel)' }
    When method post
    Then assert responseStatus == 201 || responseStatus == 409

    Given path connectionsPath
    And request { name: '#(connName)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)', models: [{ name: '#(connName)', model: '#(providerModel)' }] }
    When method post
    Then status 201
    * def endpoint = response.models[0].name

    Given path connectionsPath
    And request { name: '#(offModelConnName)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)', models: [{ name: '#(offModelConnName)', model: '#(providerModel)', enabled: false }] }
    When method post
    Then status 201
    * def offModel = response.models[0].name

    Given path connectionsPath
    And request { name: '#(offConnName)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)', enabled: false, models: [{ name: '#(offConnName)', model: '#(providerModel)' }] }
    When method post
    Then status 201
    * def offConnModel = response.models[0].name

    # no credential: refused before the caller is known, so no row
    * configure headers = {}
    Given path chatPath
    And request chatBody(endpoint)
    When method post
    Then status 401
    * def noCredentialId = responseHeader('x-iomete-request-id')
    And match noCredentialId == '#string'
    * configure headers = adminHeaders

    Given path chatPath
    And request chatBody(offModel)
    When method post
    Then status 404
    And match response.error.code == 'unknown_endpoint'
    * def offModelId = responseHeader('x-iomete-request-id')
    And match offModelId == '#string'

    Given path chatPath
    And request chatBody(offConnModel)
    When method post
    Then status 404
    And match response.error.code == 'unknown_endpoint'
    * def offConnId = responseHeader('x-iomete-request-id')
    And match offConnId == '#string'

    # the key is fake, so the provider refuses it and the gateway answers a 502 of its own
    Given path chatPath
    And request chatBody(endpoint)
    When method post
    # an install with no way out, or a busy provider, gives no verdict on the key
    * def noReply = providerBusyReply(responseStatus, response) || (response.error && gatewayNoAnswer(responseStatus, response.error.message))
    * if (noReply) karate.log('the provider gave no verdict on the key (' + responseStatus + '), its row is checked without the provider status and code')
    * if (!noReply) check(karate.match('responseStatus == 502'))
    * if (!noReply) check(karate.match("response.error.code == 'upstream_error'"))
    * def refusedId = responseHeader('x-iomete-request-id')
    And match refusedId == '#string'

    # parenthesised: a bare array literal with variables is read as JSON text
    * def expectedIds = ([refusedId, offModelId, offConnId])
    * def allIds = expectedIds.concat([noCredentialId])

    # wait for the three rows. The id of the no-credential request is read in the same query, so
    # when the others are in it has had the same time to arrive. A JS loop, not `retry until`, so a
    # query that fails while the table is missing is retried and its message kept for the failure
    * def waitForRows =
      """
      function() {
        var deadline = java.lang.System.currentTimeMillis() + 5 * 60 * 1000;
        var last = null;
        var error = null;
        while (java.lang.System.currentTimeMillis() < deadline) {
          try {
            last = karate.call('classpath:iomete/helpers/audit/list-platform-events.feature', { computeName: compute.computeName, ids: allIds, actionPrefix: 'model_gateway_chat:' }).rows;
            error = null;
            karate.log('platform_event_logs poll:', last.length, 'row(s) of', expectedIds.length);
            if (last.filter(function(r) { return expectedIds.indexOf(r.id) >= 0; }).length >= expectedIds.length) return last;
          } catch (e) {
            error = e;
            karate.log('platform_event_logs poll failed:', redact('' + e));
          }
          java.lang.Thread.sleep(10000);
        }
        var why = error ? 'the last read failed: ' + error : (last ? last.length : 0) + ' of ' + expectedIds.length + ' rows arrived: ' + karate.pretty(last);
        karate.fail('the chat audit rows are not in platform_event_logs after 5 min (' + redact('' + why) + '). Check the gateway runs with services.aiServices.platformAudit.enabled and features.internalEventStream.enabled, and that the table exists');
      }
      """
    * def rows = waitForRows()
    # the 401's row, if the gateway wrongly wrote one, would come in a later batch: wait one more
    # batch interval and read again before asserting there is none
    * java.lang.Thread.sleep(15000)
    * def rows = karate.call('classpath:iomete/helpers/audit/list-platform-events.feature', { computeName: compute.computeName, ids: allIds, actionPrefix: 'model_gateway_chat:' }).rows
    * karate.log('chat audit rows:', redact(karate.pretty(rows)))

    # one row for each identified request, none for the one with no credential
    And assert rows.length == expectedIds.length
    * def rowOf = function(id) { return rows.filter(r => r.id == id) }
    And match rowOf(refusedId) == '#[1]'
    And match rowOf(offModelId) == '#[1]'
    And match rowOf(offConnId) == '#[1]'
    And match rowOf(noCredentialId) == '#[0]'

    # every row is the admin's and a chat row's
    And match each rows contains { userId: '#(adminId)' }
    And match each rows contains { action: '#regex model_gateway_chat:.+' }

    # the refused key: it failed after the provider was called
    * def refused = rowOf(refusedId)[0]
    # without a verdict the provider's status and code are its own, so only the outcome is held
    * def refusedExpected = ({ action: 'model_gateway_chat:' + endpoint, decision: 'error', success: false })
    * if (!noReply) refusedExpected.status = '502'
    * if (!noReply) refusedExpected.code = 'upstream_error'
    And match refused contains refusedExpected

    # the disabled cases were refused by the gateway before the endpoint resolved or anything was sent
    * def denied = ({ action: 'model_gateway_chat:unknown', decision: 'deny', success: false, code: 'unknown_endpoint' })
    And match rowOf(offModelId)[0] contains denied
    And match rowOf(offConnId)[0] contains denied

    # a row never holds the prompt, a completion or a credential
    * def payloads = rows.map(r => r.payload).join('\n')
    And assert payloads.indexOf(marker) < 0
    And assert payloads.indexOf(keyValue) < 0
    And assert payloads.indexOf(token) < 0
