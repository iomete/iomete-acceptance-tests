@lock=api
Feature: Model Gateway agent aliases and the writes they refuse

  An agent calls the Model Gateway by an alias, `agent-<agent id>`, that points at one model of a
  connection. While it does, the gateway refuses a write that would leave it pointing at nothing:
  a delete of the model, a save of the connection without it, and, unless forced, a disable. Only
  a real deployment shows that the admin writes, the registry and the model route agree on this.
  The validation order, the audit rows and a chat sent by alias stay in iom-ai-services' tests.

  The scenario lists the fixed provider model `karate-model`, which has no delete endpoint, so it
  runs only where `IOMETE_ALLOW_PLATFORM_CHANGES` allows that, like `connections.feature`. The
  connection holds a fake key, and nothing here sends a request to a provider.

  The whole feature skips on platforms older than 4.1.0-rc2, which predate agent aliases (builds
  from main count as newer), and where the AI services are not enabled.

  Background:
    * if (!platformAtLeast('4.1.0-rc2')) karate.log('platform ' + platformVersion + ' predates agent aliases, skipping')
    * if (!platformAtLeast('4.1.0-rc2')) karate.abort()
    * if (!platformChangesAllowed()) karate.abort()

    * url baseUrl

    * if (!aiServicesEnabled()) karate.log('AI services are not enabled on this target, skipping')
    * if (!aiServicesEnabled()) karate.abort()

    * def connectionsPath = 'llm-gateway/v1/admin/connections'
    * def providerModelsPath = 'llm-gateway/v1/admin/provider-models'
    * def keysPath = 'llm-gateway/v1/admin/provider-keys'
    * def aliasesPath = 'llm-gateway/v1/admin/aliases'
    * def modelsPath = 'llm-gateway/v1/models'
    * def aliasName = 'agent-karate-' + runId
    * def unprefixedAlias = 'karate-alias-' + runId
    * def connName = 'karate-alias-conn-' + runId
    * def reservedConnName = 'agent-karate-conn-' + runId
    * def keyName = 'karate-alias-key-' + runId
    * def keyValue = 'karate-alias-key-value-' + runId
    # fixed: provider models cannot be deleted
    * def providerModel = 'karate-model'

    # the alias goes before its connection, whose model delete it would refuse
    * configure afterScenario =
      """
      function() {
        var failures = [];
        var steps = [
          { feature: 'classpath:iomete/helpers/ai/delete-alias.feature', args: { alias: aliasName }, what: 'alias' },
          { feature: 'classpath:iomete/helpers/ai/delete-connection.feature', args: { name: connName }, what: 'connection' },
          { feature: 'classpath:iomete/helpers/ai/delete-connection.feature', args: { name: reservedConnName }, what: 'reserved-name connection' },
          { feature: 'classpath:iomete/helpers/ai/delete-provider-key.feature', args: { key: keyName }, what: 'provider key' }
        ];
        steps.forEach(function(step) {
          try {
            karate.call(step.feature, step.args);
          } catch (e) {
            karate.log(step.what + ' teardown failed:', e);
            failures.push(step.what + ': ' + e);
          }
        });
        if (failures.length > 0) throw 'teardown failed: ' + failures.join('; ');
      }
      """

    # the AI services are enabled, so the gateway routes have to answer
    Given path aliasesPath
    When method get
    Then status 200

  Scenario: a model an agent alias points at cannot be removed, and a disable needs force
    The alias is created and set again, answering 201 then 200. A delete or a save without the
    model is refused for good; a disable passes with `force=true`, after which the alias resolves
    to nothing. Names starting `agent-` are for aliases only. With the alias gone, the model can
    be deleted.

    # delete first: `make test-one` reuses the run id, so a killed attempt leaves its objects behind
    * def clearedAlias = call read('classpath:iomete/helpers/ai/delete-alias.feature') { alias: '#(aliasName)' }
    * def clearedConnection = call read('classpath:iomete/helpers/ai/delete-connection.feature') { name: '#(connName)' }
    * def clearedKey = call read('classpath:iomete/helpers/ai/delete-provider-key.feature') { key: '#(keyName)' }

    Given path keysPath
    And request { key: '#(keyName)', value: '#(keyValue)' }
    When method post
    Then status 201

    Given path providerModelsPath
    And request { provider: 'openai', model: '#(providerModel)' }
    When method post
    Then assert responseStatus == 201 || responseStatus == 409

    Given path connectionsPath
    And request { name: '#(connName)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)', models: [{ model: '#(providerModel)' }] }
    When method post
    Then status 201
    * def modelName = response.models[0].name
    * def modelId = response.models[0].id
    And match modelId == '#uuid'

    * def target = { modelName: '#(modelName)' }
    * def aliasRow = { name: '#(aliasName)', modelId: '#(modelId)', modelName: '#(modelName)', connection: '#(connName)' }
    Given path aliasesPath, aliasName
    And request target
    When method put
    Then status 201
    And match response contains aliasRow

    Given path aliasesPath, aliasName
    And request target
    When method put
    Then status 200
    And match response contains aliasRow

    # the model route keeps its list for 5 seconds
    * configure retry = { count: 10, interval: 1000 }
    Given path modelsPath, aliasName
    And retry until responseStatus != 404
    When method get
    Then status 200
    And match response.id == aliasName

    * def inUse = { code: 'model_in_use', aliases: ['#(aliasName)'], forceable: false }
    Given path connectionsPath, connName, 'models', modelName
    When method delete
    Then status 409
    And match response.error contains inUse

    Given path connectionsPath, connName
    When method get
    Then status 200
    And match response.models[*].id == [ '#(modelId)' ]
    * def detail = response
    * def modelRow = detail.models[0]

    * copy emptied = detail
    * set emptied.models = []
    Given path connectionsPath, connName
    And request emptied
    When method put
    Then status 409
    And match response.error contains inUse

    Given path connectionsPath, connName
    When method get
    Then status 200
    And match response.models == '#[1]'
    And match response.models[0] contains { id: '#(modelId)', name: '#(modelName)', enabled: true }

    * copy disabled = modelRow
    * set disabled.enabled = false
    Given path connectionsPath, connName, 'models', modelName
    And request disabled
    When method put
    Then status 409
    And match response.error contains { code: 'model_in_use', aliases: ['#(aliasName)'], forceable: true }

    Given path connectionsPath, connName
    When method get
    Then status 200
    And match response.models[0].enabled == true

    Given path connectionsPath, connName, 'models', modelName
    And param force = true
    And request disabled
    When method put
    Then status 200
    And match response.enabled == false

    Given path modelsPath, aliasName
    And retry until responseStatus != 200
    When method get
    Then status 404
    And match response.error.code == 'unknown_endpoint'

    Given path aliasesPath, unprefixedAlias
    And request target
    When method put
    Then status 400
    And match response.error.code == 'invalid_configuration'
    And match response.error.message contains 'alias name must match'

    # valid but for its name
    Given path connectionsPath
    And request { name: '#(reservedConnName)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)' }
    When method post
    Then status 400
    And match response.error.code == 'invalid_configuration'
    And match response.error.message contains 'kept for agent aliases'

    Given path aliasesPath, aliasName
    When method delete
    Then status 204

    Given path connectionsPath, connName, 'models', modelName
    When method delete
    Then status 204

    Given path connectionsPath, connName
    When method get
    Then status 200
    And match response.models == '#[0]'
