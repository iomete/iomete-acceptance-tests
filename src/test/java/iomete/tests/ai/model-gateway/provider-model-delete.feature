@lock=api
Feature: Model Gateway provider model delete, refused while a connection serves the model

  A provider model is an id the gateway lists as attachable to a provider's connections. Deleting
  one is refused while any connection model serves it, naming those connections and the agent
  aliases on their models, so nothing in use disappears by accident. Only a real deployment shows
  that the admin write, the registry and the alias guard agree on this. The admin gate, the audit
  row and the delete's other refusals stay in iom-ai-services' tests.

  Everything here is per run, the provider model included, and `make cleanup-run` sweeps it.
  Provider models and aliases are platform-wide, so the feature runs only where
  `IOMETE_ALLOW_PLATFORM_CHANGES` allows that, like the other Model Gateway features that list
  one. The connections hold a fake key, and nothing here sends a request to a provider.

  The whole feature skips on platforms older than 4.2.0, which predate the delete (builds from main
  count as newer), and where the AI services are not enabled.

  Background:
    * if (!platformAtLeast('4.2.0')) karate.log('platform ' + platformVersion + ' predates the provider model delete, skipping')
    * if (!platformAtLeast('4.2.0')) karate.abort()
    * if (!platformChangesAllowed()) karate.abort()

    * url baseUrl

    * if (!aiServicesEnabled()) karate.log('AI services are not enabled on this target, skipping')
    * if (!aiServicesEnabled()) karate.abort()

    * def connectionsPath = 'llm-gateway/v1/admin/connections'
    * def providerModelsPath = 'llm-gateway/v1/admin/provider-models'
    * def keysPath = 'llm-gateway/v1/admin/provider-keys'
    * def aliasesPath = 'llm-gateway/v1/admin/aliases'
    # the run id goes last, or before another `-`, so the cleanup-run sweep finds a leftover
    * def providerModel = 'karate-pm-' + runId
    # sorted: the refusal lists the connections in name order
    * def connA = 'karate-pmdel-a-' + runId
    * def connB = 'karate-pmdel-b-' + runId
    * def keyName = 'karate-pmdel-key-' + runId
    * def keyValue = 'karate-pmdel-key-value-' + runId
    * def aliasName = 'agent-karate-pmdel-' + runId

    # the alias goes before the connections, whose model delete it would refuse, and the provider
    # model after them, since a connection serving it would refuse its delete
    * configure afterScenario =
      """
      function() {
        var failures = [];
        var steps = [
          { feature: 'classpath:iomete/helpers/ai/delete-alias.feature', args: { alias: aliasName }, what: 'alias' },
          { feature: 'classpath:iomete/helpers/ai/delete-connection.feature', args: { name: connA }, what: 'connection ' + connA },
          { feature: 'classpath:iomete/helpers/ai/delete-connection.feature', args: { name: connB }, what: 'connection ' + connB },
          { feature: 'classpath:iomete/helpers/ai/delete-provider-model.feature', args: { provider: 'openai', model: providerModel }, what: 'provider model' },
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
    Given path providerModelsPath
    When method get
    Then status 200

  Scenario: a provider model two connections serve cannot be deleted until both drop it
    The refusal names both connections, and the alias once one points at a model; it changes
    nothing. With the alias and both connection models gone the delete answers 204, the id
    leaves the list and cannot be attached again, and a second delete answers 404. An id the
    delete route could never address is refused when listed.

    # delete first: `make test-one` reuses the run id, so a killed attempt leaves its objects behind
    * def clearedAlias = call read('classpath:iomete/helpers/ai/delete-alias.feature') { alias: '#(aliasName)' }
    * def clearedA = call read('classpath:iomete/helpers/ai/delete-connection.feature') { name: '#(connA)' }
    * def clearedB = call read('classpath:iomete/helpers/ai/delete-connection.feature') { name: '#(connB)' }
    * def clearedModel = call read('classpath:iomete/helpers/ai/delete-provider-model.feature') { provider: 'openai', model: '#(providerModel)' }
    * def clearedKey = call read('classpath:iomete/helpers/ai/delete-provider-key.feature') { key: '#(keyName)' }

    Given path keysPath
    And request { key: '#(keyName)', value: '#(keyValue)' }
    When method post
    Then status 201

    Given path providerModelsPath
    And request { provider: 'openai', model: '#(providerModel)' }
    When method post
    Then status 201
    And match response contains { provider: 'openai', model: '#(providerModel)' }

    Given path connectionsPath
    And request { name: '#(connA)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)', models: [{ model: '#(providerModel)' }] }
    When method post
    Then status 201
    * def modelA = response.models[0].name

    Given path connectionsPath
    And request { name: '#(connB)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)', models: [{ model: '#(providerModel)' }] }
    When method post
    Then status 201
    * def modelB = response.models[0].name

    # a pair two connections serve: refused, naming both and no alias
    Given path providerModelsPath, 'openai', providerModel
    When method delete
    Then status 409
    And match response.error contains { code: 'provider_model_in_use', connections: ['#(connA)', '#(connB)'] }
    And match response.error.aliases == '#notpresent'

    Given path providerModelsPath
    And param provider = 'openai'
    When method get
    Then status 200
    And match response.items[*].model contains providerModel

    Given path connectionsPath, connA
    When method get
    Then status 200
    And match response.models[*].name == [ '#(modelA)' ]

    Given path connectionsPath, connB
    When method get
    Then status 200
    And match response.models[*].name == [ '#(modelB)' ]

    # with an alias on one of the serving models, the refusal names it too
    Given path aliasesPath, aliasName
    And request { modelName: '#(modelA)' }
    When method put
    Then status 201

    Given path providerModelsPath, 'openai', providerModel
    When method delete
    Then status 409
    And match response.error contains { code: 'provider_model_in_use', connections: ['#(connA)', '#(connB)'], aliases: ['#(aliasName)'] }

    Given path providerModelsPath
    And param provider = 'openai'
    When method get
    Then status 200
    And match response.items[*].model contains providerModel

    Given path connectionsPath, connA
    When method get
    Then status 200
    And match response.models[*].name == [ '#(modelA)' ]

    Given path connectionsPath, connB
    When method get
    Then status 200
    And match response.models[*].name == [ '#(modelB)' ]

    # the alias goes first, since it would refuse the delete of its model
    Given path aliasesPath, aliasName
    When method delete
    Then status 204

    Given path connectionsPath, connA, 'models', modelA
    When method delete
    Then status 204

    Given path connectionsPath, connB, 'models', modelB
    When method delete
    Then status 204

    Given path providerModelsPath, 'openai', providerModel
    When method delete
    Then status 204

    Given path providerModelsPath
    And param provider = 'openai'
    When method get
    Then status 200
    And match response.items[*].model !contains providerModel

    # the list is what makes an id attachable
    Given path connectionsPath, connA, 'models'
    And request { model: '#(providerModel)' }
    When method post
    Then status 400
    And match response.error.code == 'unknown_provider_model'

    Given path providerModelsPath, 'openai', providerModel
    When method delete
    Then status 404
    And match response.error.code == 'unknown_provider_model'

    # the router redirects a path with an empty, `.` or `..` segment before the delete runs, so
    # such a row could never be removed: the list refuses it
    * def emptySegment = providerModel + '//b'
    Given path providerModelsPath
    And request { provider: 'openai', model: '#(emptySegment)' }
    When method post
    Then status 400
    And match response.error.code == 'invalid_configuration'

    * def dotSegment = providerModel + '/./b'
    Given path providerModelsPath
    And request { provider: 'openai', model: '#(dotSegment)' }
    When method post
    Then status 400
    And match response.error.code == 'invalid_configuration'

    * def dotDotSegment = providerModel + '/../b'
    Given path providerModelsPath
    And request { provider: 'openai', model: '#(dotDotSegment)' }
    When method post
    Then status 400
    And match response.error.code == 'invalid_configuration'
