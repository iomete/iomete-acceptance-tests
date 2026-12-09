@ignore
Feature: Delete the Model Gateway aliases, connections, provider models and provider keys this run left behind.
  Call with:
    karate.call('classpath:iomete/helpers/ai/delete-run-gateway-objects.feature')
  Every Model Gateway feature deletes its own objects in an afterScenario, which a cancelled or
  killed run never reaches. This removes the ones whose name carries this run's id: `-{runId}` at
  the end, or followed by another `-` (a per-attempt suffix). Another run's objects never match.
  Aliases must start with `agent-`, so an alias matches as `agent-karate-...` with the run id.
  Aliases go first, since a model an alias points at cannot be deleted, then connections, since
  a provider model a connection serves and a key a connection points at are both refused. The
  fixed provider models carry no run id, so they never match. Does nothing where the AI services
  are not enabled, or when the run id is shorter than a generated one (a short id set by hand can
  match other runs).
  Returns removed and failed, lists of names; a list or delete that fails is reported there, not
  thrown, and the other half of the sweep still runs.

  Scenario: delete this run's aliases, connections, provider models and provider keys
    * def removed = []
    * def failed = []
    * if (!aiServicesEnabled()) karate.abort()
    # A generated run id is at least 9 characters. A shorter one set by hand can be a word other
    # runs' names hold (`key` matches `-key-` in every provider key), so skip rather than risk them.
    * if (runId.length < 9) karate.log("run id " + runId + " is shorter than 9 characters, so the Model Gateway sweep is skipped: it could match other runs' objects")
    * if (runId.length < 9) karate.abort()
    * def ownedByRun = function(name) { return !!name && name.indexOf('karate-') == 0 && (name.endsWith('-' + runId) || name.indexOf('-' + runId + '-') >= 0) }

    # a gateway from before agent aliases (4.1.0-rc2) has no alias route and answers 404
    Given url baseUrl
    And path 'llm-gateway/v1/admin/aliases'
    When method get
    * if (responseStatus != 200 && responseStatus != 404) failed.push('listing aliases: ' + responseStatus)
    * def aliasOwnedByRun = function(name) { return !!name && name.indexOf('agent-') == 0 && ownedByRun(name.substring('agent-'.length)) }
    * def aliases = responseStatus == 200 ? karate.filter(karate.map(response.items || [], a => a.name), aliasOwnedByRun) : []

    * def deleteAlias =
      """
      function(name) {
        try {
          karate.call('classpath:iomete/helpers/ai/delete-alias.feature', { alias: name });
          removed.push('alias ' + name);
        } catch (e) { failed.push('alias ' + name + ': ' + e); }
      }
      """
    * karate.forEach(aliases, deleteAlias)

    Given url baseUrl
    And path 'llm-gateway/v1/admin/connections'
    When method get
    * if (responseStatus != 200) failed.push('listing connections: ' + responseStatus)
    * def connections = responseStatus == 200 ? karate.filter(karate.map(response.items || [], c => c.name), ownedByRun) : []

    * def deleteConnection =
      """
      function(name) {
        try {
          karate.call('classpath:iomete/helpers/ai/delete-connection.feature', { name: name });
          removed.push('connection ' + name);
        } catch (e) { failed.push('connection ' + name + ': ' + e); }
      }
      """
    * karate.forEach(connections, deleteConnection)

    # before the delete route (4.2.0) only the fixed provider models were listed, so none match
    Given url baseUrl
    And path 'llm-gateway/v1/admin/provider-models'
    When method get
    * if (responseStatus != 200) failed.push('listing provider models: ' + responseStatus)
    * def providerModels = responseStatus == 200 ? karate.filter(response.items || [], m => ownedByRun(m.model)) : []

    * def deleteProviderModel =
      """
      function(m) {
        try {
          karate.call('classpath:iomete/helpers/ai/delete-provider-model.feature', { provider: m.provider, model: m.model });
          removed.push('provider model ' + m.provider + '/' + m.model);
        } catch (e) { failed.push('provider model ' + m.provider + '/' + m.model + ': ' + e); }
      }
      """
    * karate.forEach(providerModels, deleteProviderModel)

    Given url baseUrl
    And path 'llm-gateway/v1/admin/provider-keys'
    When method get
    * if (responseStatus != 200) failed.push('listing provider keys: ' + responseStatus)
    * def keys = responseStatus == 200 ? karate.filter(karate.map(response || [], k => k.key), ownedByRun) : []

    * def deleteKey =
      """
      function(key) {
        try {
          karate.call('classpath:iomete/helpers/ai/delete-provider-key.feature', { key: key });
          removed.push('provider key ' + key);
        } catch (e) { failed.push('provider key ' + key + ': ' + e); }
      }
      """
    * karate.forEach(keys, deleteKey)
