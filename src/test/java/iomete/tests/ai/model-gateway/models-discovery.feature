@lock=api
Feature: Model Gateway model discovery, the list of models a caller can use

  `GET llm-gateway/v1/models` and `GET llm-gateway/v1/models/{id}` are the data plane's discovery
  routes, in the shape OpenAI's SDKs read: a list of entries, each with exactly `id`, `object`,
  `created` and `owned_by`. They list the models the chat route would send on, and the name an
  entry carries is the one a caller sends as `model`. What only the real gateway and registry can
  show is that a model created through the admin API appears under that name, that switching the
  model or its connection off removes it, and that the route refuses a caller without a token.

  A replica keeps the list for 5 seconds, so a change shows within that time and the scenario waits
  for it with a bounded retry, never a fixed sleep. The list is the same for every caller and holds
  every run's models, so the scenario looks only for its own and never asserts the whole list.
  A caller refused for lacking the use permission (403) is left out until that permission is
  deployed; the other shapes of a model the list leaves out stay in iom-ai-services' tests.

  The feature skips on platforms older than 4.1.0, where the route first ships (builds from main
  count as newer), and where the AI services are not enabled. Where they are enabled, the gateway
  route has to work, so a 404 on it fails.

  Background:
    * if (!platformAtLeast('4.1.0')) karate.log('platform ' + platformVersion + ' predates the Model Gateway model discovery route, skipping')
    * if (!platformAtLeast('4.1.0')) karate.abort()

    * url baseUrl

    * if (!aiServicesEnabled()) karate.log('AI services are not enabled on this target, skipping')
    * if (!aiServicesEnabled()) karate.abort()

    * def modelsPath = 'llm-gateway/v1/models'
    * def connectionsPath = 'llm-gateway/v1/admin/connections'
    * def providerModelsPath = 'llm-gateway/v1/admin/provider-models'
    * def keysPath = 'llm-gateway/v1/admin/provider-keys'
    # the endpoint name the gateway derives is `{connection}-{model}`, capped at 63 characters, so the
    # connection name stays short. Named per attempt as well as per run, like the other Model Gateway
    # features: a repeat under the same run id must not meet an earlier attempt's models in the list
    * def attempt = (Java.type('java.util.UUID').randomUUID() + '').replace(/-/g, '').substring(0, 6)
    * def connName = 'karate-disc-' + runId + '-' + attempt
    * def keyName = 'karate-disc-key-' + runId + '-' + attempt
    # fake: nothing here reaches a provider
    * def keyValue = 'karate-disc-key-value-' + runId + '-' + attempt
    # fixed: provider models cannot be deleted, and these two are the ones the other features list
    * def firstProviderModel = 'karate-model'
    * def secondProviderModel = 'karate-test-model'
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    # the list holds the id of a model of this scenario's, or not
    * def listed = function(data, id) { return data.filter(m => m.id == id).length == 1 }

    # teardown: back to admin first, since a scenario may have cleared the headers. The connection
    # goes before its key; each step is a no-op when its object is gone
    * configure afterScenario =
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

    # the AI services are enabled, so the gateway routes have to answer
    Given path connectionsPath
    When method get
    Then status 200

  Scenario: a model appears under the name callers send and leaves the list when it or its connection is switched off
    A model created enabled is listed as exactly `id`, `object`, `created` and `owned_by`, and read
    by id. Switching it off drops it and its id answers 404, while a second model of the connection
    stays. Switching the connection off drops that one too.
    * if (!platformChangesAllowed()) karate.log('IOMETE_ALLOW_PLATFORM_CHANGES is not true, skipping a test that lists provider models')
    * if (!platformChangesAllowed()) karate.abort()

    * configure retry = { count: 20, interval: 1000 }

    Given path keysPath
    And request { key: '#(keyName)', value: '#(keyValue)' }
    When method post
    Then status 201

    # 201, or 409 once any run listed them (there is no delete)
    Given path providerModelsPath
    And request { provider: 'openai', model: '#(firstProviderModel)' }
    When method post
    Then assert responseStatus == 201 || responseStatus == 409
    Given path providerModelsPath
    And request { provider: 'openai', model: '#(secondProviderModel)' }
    When method post
    Then assert responseStatus == 201 || responseStatus == 409

    # an enabled connection with one enabled model, then a second model added to it. The gateway derives
    # the name, so the later calls use the one it returned
    Given path connectionsPath
    And request { name: '#(connName)', provider: 'openai', authType: 'static_bearer', secretRef: '#(keyName)', models: [{ name: '#(connName)', model: '#(firstProviderModel)' }] }
    When method post
    Then status 201
    * def firstId = response.models[0].name

    Given path connectionsPath, connName, 'models'
    And request { model: '#(secondProviderModel)' }
    When method post
    Then status 201
    * def secondId = response.name

    # both show within the list's 5 s window
    Given path modelsPath
    And retry until listed(response.data, firstId) && listed(response.data, secondId)
    When method get
    Then status 200
    And match response.object == 'list'
    * def entry = response.data.filter(m => m.id == firstId)[0]
    # exactly these four fields, with the creation time in Unix seconds and the one owner it ever names
    And match entry == { id: '#(firstId)', object: 'model', created: '#number', owned_by: 'iomete' }
    And assert entry.created > 1700000000 && entry.created < 4000000000

    # by id: the same entry. Another replica may still hold an older list, so this is polled too
    Given path modelsPath, firstId
    And retry until responseStatus == 200
    When method get
    Then status 200
    And match response == entry

    # the model switched off leaves the list and its id answers 404, the connection's other model stays
    Given path connectionsPath, connName
    When method get
    Then status 200
    * def firstModel = response.models.filter(m => m.name == firstId)[0]
    * set firstModel.enabled = false
    Given path connectionsPath, connName, 'models', firstId
    And request firstModel
    When method put
    Then status 200

    Given path modelsPath
    And retry until !listed(response.data, firstId) && listed(response.data, secondId)
    When method get
    Then status 200

    Given path modelsPath, firstId
    And retry until responseStatus == 404
    When method get
    Then status 404
    And match response.error.code == 'unknown_endpoint'

    Given path modelsPath, secondId
    And retry until responseStatus == 200
    When method get
    Then status 200
    And match response.id == secondId

    # the connection switched off takes every model of it along. The body is the connection without its
    # models, which the service keeps when they are omitted
    Given path connectionsPath, connName
    When method get
    Then status 200
    * def detail = response
    * set detail.enabled = false
    * remove detail.models
    Given path connectionsPath, connName
    And request detail
    When method put
    Then status 200
    And match response.enabled == false

    Given path modelsPath
    And retry until !listed(response.data, secondId)
    When method get
    Then status 200

  Scenario: a request without a token is a 401
    The routes refuse a caller before they look at any model, so this needs nothing from the
    platform's state and runs wherever the gateway does. The by-id route runs the same
    authentication step, so the list alone is asked.
    * configure headers = {}

    Given path modelsPath
    When method get
    Then status 401
    And match response.error.code == 'invalid_token'
