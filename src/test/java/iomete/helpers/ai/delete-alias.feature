@ignore
Feature: Delete a Model Gateway agent alias by name.
  Cleanup helper for tests that set their own alias — call it with:
    karate.call('classpath:iomete/helpers/ai/delete-alias.feature', { alias: 'agent-karate-1' })
  Does nothing if the alias does not exist. An alias goes before its model: the gateway refuses
  to delete a model an alias points at.

  Scenario: delete the alias if it exists
    # an alias that is gone, or a gateway that is not routed, answers 404: nothing to remove
    Given url baseUrl
    And path 'llm-gateway/v1/admin/aliases', alias
    When method delete
    Then assert responseStatus == 204 || responseStatus == 404
