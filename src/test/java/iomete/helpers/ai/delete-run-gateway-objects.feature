@ignore
Feature: Delete the Model Gateway connections and provider keys this run left behind.
  Call with:
    karate.call('classpath:iomete/helpers/ai/delete-run-gateway-objects.feature')
  Every Model Gateway feature deletes its own objects in an afterScenario, which a cancelled or
  killed run never reaches. This removes the ones whose name carries this run's id: `-{runId}` at
  the end, or followed by another `-` (a per-attempt suffix). Another run's objects never match.
  Connections go first, since a key a connection points at is refused. The provider models stay:
  the gateway has no delete for them. Does nothing where the AI services are not enabled, or
  when the run id is shorter than a generated one (a short id set by hand can match other runs).
  Returns removed and failed, lists of names; a list or delete that fails is reported there, not
  thrown, and the other half of the sweep still runs.

  Scenario: delete this run's connections, then its provider keys
    * def removed = []
    * def failed = []
    * if (!aiServicesEnabled()) karate.abort()
    # A generated run id is at least 9 characters. A shorter one set by hand can be a word other
    # runs' names hold (`key` matches `-key-` in every provider key), so skip rather than risk them.
    * if (runId.length < 9) karate.log("run id " + runId + " is shorter than 9 characters, so the Model Gateway sweep is skipped: it could match other runs' objects")
    * if (runId.length < 9) karate.abort()
    * def ownedByRun = function(name) { return !!name && name.indexOf('karate-') == 0 && (name.endsWith('-' + runId) || name.indexOf('-' + runId + '-') >= 0) }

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
