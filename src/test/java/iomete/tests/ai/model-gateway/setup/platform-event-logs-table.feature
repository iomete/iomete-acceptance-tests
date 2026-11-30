@ignore
Feature: Create the platform event log table, as the docs tell an admin to (setup).
  Usage: karate.callSingle('classpath:iomete/tests/ai/model-gateway/setup/platform-event-logs-table.feature', { domain: domain })

  The Model Gateway's admin rows go to this table through the event stream, and nothing creates
  it. The table is shared and never dropped, and stays after the run.

  Scenario: create the table if it is missing
    * def compute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    * karate.call('classpath:iomete/helpers/audit/create-platform-event-logs-table.feature', { domain: domain, computeName: compute.computeName, computeDataPlane: compute.computeDataPlane })
