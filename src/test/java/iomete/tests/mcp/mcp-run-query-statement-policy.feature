@lock=api
Feature: MCP server - run_query denies a write statement on the default policy

  run_query is read-only by default: the server's statement policy is select_only, which refuses a
  DROP before anything is submitted. This is the deployed main flow, through the gateway as the
  suite's admin. It needs no compute, so the call passes only a domain and the SQL. CTAS, DELETE and
  UPDATE, and the multi-statement deny, are covered by iom-mcp-server's unit tests
  (internal/enforcer, internal/safety).
  The feature assumes the chart default (select_only); nothing in the API exposes the configured policy.
  A DROP is only denied under select_only: under high_risk_only it is asked to confirm instead, so the
  scenario takes the IOMETE_ALLOW_PLATFORM_CHANGES gate, which only disposable environments set.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.0.0')) { karate.log('MCP ships from 4.0.0, skipping on ' + platformVersion); karate.abort() }
    # MCP is off by default for customers
    * if (!mcpServerEnabled) { karate.log('MCP is off on this environment, skipping'); karate.abort() }
    # the flag turns on the server and its /mcp route together, so a wrong answer here is a fault
    Given url mcpBaseUrl
    And path 'mcp', 'version'
    When method get
    Then status 200
    And match response.service == 'iom-mcp-server'
    * url baseUrl
    * def callTool = function(name, args, allowToolError){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: args, allowToolError: !!allowToolError }) }
    # a table that does not exist, so a statement that got through would find nothing to change
    * def table = 'spark_catalog.default.karate_policy_' + runId.replace(/[^A-Za-z0-9_]/g, '_')

  Scenario: run_query denies DROP TABLE under the select_only policy
    * if (!platformChangesAllowed()) karate.log('IOMETE_ALLOW_PLATFORM_CHANGES is not true, skipping: a write is only denied under select_only, and under another policy it can run')
    * if (!platformChangesAllowed()) karate.abort()
    * def denied = callTool('run_query', { domain: domain, sql: 'DROP TABLE ' + table }, true)
    * match denied.result.isError == true
    * match denied.structuredContent contains { code: 'denied.statement_policy' }
    * match denied.structuredContent.details contains { reason: 'statement_not_select_only', statement_category: 'persistent_mutation' }
    # denied before submission, so no query exists to point at
    * match denied.structuredContent.query_id == '#notpresent'
    * match denied.structuredContent.details.query_id == '#notpresent'
