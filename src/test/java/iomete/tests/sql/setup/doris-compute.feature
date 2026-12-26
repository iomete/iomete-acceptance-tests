@ignore
Feature: The Interactive SQL (Doris) compute the Doris features share, invoked once per run via karate.callSingle.
  Run-owned, named fixtures.dorisCompute, and removed by make cleanup-run. Callers check
  dorisComputesEnabled first. Returns computeName and computeId.

  Scenario: get or create the shared Doris compute
    * def created = karate.call('classpath:iomete/helpers/compute/create-doris-compute.feature', { domain: domain, name: fixtures.dorisCompute })
    * def computeName = created.computeName
    * def computeId = created.computeId
