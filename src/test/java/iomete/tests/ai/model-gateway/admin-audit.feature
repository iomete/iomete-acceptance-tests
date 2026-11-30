@lock=stream
Feature: Model Gateway admin audit, every admin change leaves a row in platform_event_logs

  The gateway hands one row to the platform's event stream for each admin write that succeeded
  and for each write it refuses itself, and the stream appends it to
  spark_catalog.iomete_system_db.platform_event_logs. A row only appears if the whole path works:
  the gateway's sink, the chart's settings that turn it on, the service token and the event
  stream's writer. Nothing else in the suite sees it, since sending leaves no trace in the API.

  An install that does not run the gateway's audit sink (`services.aiServices.platformAudit.enabled`
  and `features.internalEventStream.enabled`) fails this feature after the wait, it does not skip.

  Left to iom-ai-services' tests: the other routes' rows (model and provider-model writes, the
  connection test), the refusals other than a taken name, the reserve for refusal rows and the
  sink's delivery rules.

  Like connections.feature, it lists the fixed provider model `karate-model`, which no run can
  delete, so it only runs where the install allows platform changes, on 4.2.0 and later, and where
  the AI services are enabled. It also skips when the shared compute runs on a remote data plane, which
  has not been run yet.

  Background:
    # the gateway's admin audit rows first ship in 4.2.0 (builds from main count as newer)
    * if (!platformAtLeast('4.2.0')) karate.log('platform ' + platformVersion + ' predates the Model Gateway admin audit, skipping')
    * if (!platformAtLeast('4.2.0')) karate.abort()
    * if (!platformChangesAllowed()) karate.abort()
    * url baseUrl
    * if (!aiServicesEnabled()) karate.log('AI services are not enabled on this target, skipping')
    * if (!aiServicesEnabled()) karate.abort()

    * def compute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    # the table is read through the shared compute's spark_catalog, which a compute on a remote data plane may not share with the platform's event stream; not run there yet
    * if (isRemotePlane(compute.computeDataPlane)) karate.log('shared compute is on a remote data plane, reading platform_event_logs there is not verified yet, skipping')
    * if (isRemotePlane(compute.computeDataPlane)) karate.abort()
    # nothing creates the table, and the gateway's rows are lost until it exists
    * karate.callSingle('classpath:iomete/tests/ai/model-gateway/setup/platform-event-logs-table.feature', { domain: domain })

    * def connectionsPath = 'llm-gateway/v1/admin/connections'
    * def providerModelsPath = 'llm-gateway/v1/admin/provider-models'
    * def keysPath = 'llm-gateway/v1/admin/provider-keys'
    # named per attempt as well as per run: a repeat under the same run id (a CI retry, `make test-one`)
    # would otherwise find its earlier attempt's rows, which stay in the table
    * def attempt = (Java.type('java.util.UUID').randomUUID() + '').replace(/-/g, '').substring(0, 6)
    * def connName = 'karate-audit-conn-' + runId + '-' + attempt
    * def modelName = 'karate-audit-model-' + runId + '-' + attempt
    * def keyName = 'karate-audit-key-' + runId + '-' + attempt
    * def keyValue = 'karate-audit-key-value-' + runId + '-' + attempt
    # fixed: provider models cannot be deleted
    * def providerModel = 'karate-model'
    # the first value of a response header, whatever its case
    * def responseHeader = function(name) { var all = karate.get('responseHeaders'); for (var k in all) { if (k.toLowerCase() == name.toLowerCase()) return all[k][0]; } return null; }
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }

    # the connection goes before its key, models first; each is a no-op when it is gone
    * def teardown =
      """
      function() {
        karate.configure('headers', adminHeaders);
        var failures = [];
        var steps = [
          { feature: 'classpath:iomete/helpers/ai/delete-connection.feature', args: { name: connName }, what: 'connection' },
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

  Scenario: a connection's create, update and delete, and a refused create, each leave one row, a read none
    Exactly four rows follow: three changes with success true, and a second create under the
    taken name with success false and its error code, each naming the admin. Reads add none.
    Rows arrive in batches, so it waits up to 5 minutes, and fails, never skips.
    # who the rows must name: the admin the suite acts as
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

    # create
    Given path connectionsPath
    And request { name: '#(connName)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)', models: [{ name: '#(modelName)', model: '#(providerModel)' }] }
    When method post
    Then status 201
    * def createRequestId = responseHeader('x-iomete-request-id')

    # the same name again is refused by the gateway itself
    Given path connectionsPath
    And request { name: '#(connName)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)', models: [{ name: '#(modelName)', model: '#(providerModel)' }] }
    When method post
    Then status 409
    And match response.error.code == 'name_taken'
    * def refusalRequestId = responseHeader('x-iomete-request-id')

    # reads: the list and the detail. Their request ids are kept, since a read has no name to find its row by
    Given path connectionsPath
    When method get
    Then status 200
    * def listRequestId = responseHeader('x-iomete-request-id')
    Given path connectionsPath, connName
    When method get
    Then status 200
    * def detailRequestId = responseHeader('x-iomete-request-id')
    * def detail = response

    # update: a full replace
    * set detail.enabled = false
    Given path connectionsPath, connName
    And request detail
    When method put
    Then status 200
    * def updateRequestId = responseHeader('x-iomete-request-id')

    # delete: the models first (their own rows carry the model's name, not the connection's), then the connection
    * def removed = call read('classpath:iomete/helpers/ai/delete-connection.feature') { name: '#(connName)' }
    Given path connectionsPath, connName
    When method get
    Then status 404

    # wait for the sink and the event stream to deliver the four rows. A JS loop, not
    # `retry until`, so a query that fails while the table is missing is retried and its message
    # kept for the failure
    * def waitForRows =
      """
      function() {
        var deadline = java.lang.System.currentTimeMillis() + 5 * 60 * 1000;
        var last = null;
        var error = null;
        while (java.lang.System.currentTimeMillis() < deadline) {
          try {
            last = karate.call('classpath:iomete/helpers/audit/list-platform-events.feature', { computeName: compute.computeName, names: [connName] }).rows;
            error = null;
            karate.log('platform_event_logs poll:', last.length, 'row(s) for', connName);
            if (last.length >= 4) return last;
          } catch (e) {
            error = e;
            karate.log('platform_event_logs poll failed:', redact('' + e));
          }
          java.lang.Thread.sleep(10000);
        }
        var why = error ? 'the last read failed: ' + error : (last ? last.length : 0) + ' of 4 rows arrived: ' + karate.pretty(last);
        karate.fail('the audit rows for ' + connName + ' are not in platform_event_logs after 5 min (' + redact('' + why) + '). Check the gateway runs with services.aiServices.platformAudit.enabled and features.internalEventStream.enabled, and that the table exists');
      }
      """
    * def rows = waitForRows()
    * karate.log('audit rows:', redact(karate.pretty(rows)))

    # exactly the four: the reads, and the model rows (another name), added none
    And match rows == '#[4]'
    * def byAction = function(action, success) { return rows.filter(r => r.action == action && r.success == success) }
    * def createRows = byAction('model_gateway:create_connection', true)
    * def refusalRows = byAction('model_gateway:create_connection', false)
    * def updateRows = byAction('model_gateway:update_connection', true)
    * def deleteRows = byAction('model_gateway:delete_connection', true)
    And match createRows == '#[1]'
    And match refusalRows == '#[1]'
    And match updateRows == '#[1]'
    And match deleteRows == '#[1]'

    # every row is the admin's, and a row's id is the request id its response carried (the delete's
    # response is read inside the cleanup helper, so its row is only checked for being a fourth, distinct id)
    And match each rows contains { userId: '#(adminId)', name: '#(connName)' }
    And match createRows[0].id == createRequestId
    And match refusalRows[0].id == refusalRequestId
    And match updateRows[0].id == updateRequestId
    And assert deleteRows[0].id != createRequestId && deleteRows[0].id != refusalRequestId && deleteRows[0].id != updateRequestId

    # a write that succeeded carries its name and the status the handler answered with
    And match karate.fromString(createRows[0].payload) == { name: '#(connName)', status: 201 }
    And match karate.fromString(updateRows[0].payload) == { name: '#(connName)', status: 200 }
    And match karate.fromString(deleteRows[0].payload) == { name: '#(connName)', status: 204 }

    # the reads left no row: by their request ids, since an erroneous row of the list read would carry
    # no name, and the name filter above would never have shown it. The writes after the reads have
    # arrived by now, and a sink delivers in order, so a row of a read would be here too
    * def readRows = karate.call('classpath:iomete/helpers/audit/list-platform-events.feature', { computeName: compute.computeName, ids: [listRequestId, detailRequestId] }).rows
    And match readRows == []

    # the refusal carries the status and the error code, and the target's name
    And match karate.fromString(refusalRows[0].payload) == { name: '#(connName)', status: 409, code: 'name_taken' }

    # nothing of the request or the stored credential in any payload: not the secret reference, the key
    # value, the auth type, the provider or the model
    * def payloads = rows.map(r => r.payload).join('\n')
    And assert payloads.indexOf(keyName) < 0
    And assert payloads.indexOf(keyValue) < 0
    And assert payloads.indexOf('static_bearer') < 0
    And assert payloads.indexOf('openai') < 0
    And assert payloads.indexOf(providerModel) < 0
