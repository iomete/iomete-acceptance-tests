@ignore
Feature: A compute that stays STOPPED, for the MCP refusal of a stopped compute (invoked via karate.callSingle).
  Fixed-name and long-lived like the compat compute (`stoppedCompute` in karate-config.js: per run in a run's
  own domain, shared in the `karate` domain). It is looked up first, so one that already exists is only stopped.
  A new one is created with skipReadiness (no wait for ACTIVE, no warm-up query) and stopped straight away:
  the platform accepts a stop in any state, a compute that is still STARTING included.
  Nothing else uses it, so it stays STOPPED between runs; the run's domain delete removes it, and the shared one is left alone. Returns computeName and computeId.

  Scenario: get or create the compute, then make sure it is STOPPED
    * karate.callSingle('classpath:iomete/helpers/domain/ensure-domain.feature', { domain: domain })
    * def computeName = stoppedCompute
    Given url baseUrl
    And path 'api/v2/domains/' + domain + '/compute'
    When method get
    Then status 200
    * def existing = response.items.find(c => c.name == computeName)
    * def created = existing ? existing : karate.call('classpath:iomete/helpers/compute/create-compute.feature', { name: computeName, skipReadiness: true })
    * def computeId = existing ? existing.id : created.computeId
    # a no-op when it is already stopped, which waits for STOPPED either way
    * karate.call('classpath:iomete/helpers/compute/cleanup.feature', { computeId: computeId })
