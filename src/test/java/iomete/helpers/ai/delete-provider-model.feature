@ignore
Feature: Delete one Model Gateway provider model, a provider and model id pair, from the provider model list.
  Cleanup helper for tests that listed their own provider model — call it with:
    karate.call('classpath:iomete/helpers/ai/delete-provider-model.feature', { provider: 'openai', model: 'karate-pm-1' })
  Does nothing if the pair is not listed. A pair a connection still serves is refused (409
  provider_model_in_use), so delete the connections, or their models, first. The model id is the
  rest of the path, so it is appended to the url as it is: `path` would encode a `/` in it.

  Scenario: delete the provider model if it is listed
    # a pair that is gone, or a gateway without the route, answers 404: nothing to remove
    Given url baseUrl + '/llm-gateway/v1/admin/provider-models/' + provider + '/' + model
    When method delete
    Then assert responseStatus == 204 || responseStatus == 404
