@lock=sql
Feature: MCP server - describe_table reads a table's partition spec and properties live

  `describe_table` answers from the data catalog, as of the last catalog-sync run, and adds a
  `live_metadata` block read from the platform's schema server: the partition spec and table
  properties the console shows. The scenario describes the shared catalog fixture's partitioned
  Iceberg table, covering the route from MCP through iom-sql to the schema server.

  Background:
    * url baseUrl
    # the first release carrying live_metadata; a placeholder until the release that ships it is known
    * if (!platformAtLeast('4.2.0')) karate.log('platform ' + platformVersion + ' predates describe_table live metadata, skipping')
    * if (!platformAtLeast('4.2.0')) karate.abort()
    * if (!mcpServerEnabled) { karate.log('MCP is off on this environment, skipping'); karate.abort() }
    # a lowered response cap trims or drops live_metadata, which this scenario's full response needs
    * if (mcpMaxBytes != null && mcpMaxBytes < 16384) karate.log('MCP_MAX_BYTES is ' + mcpMaxBytes + ' on this install, below the 16 KiB this scenario\'s full response needs; skipping')
    * if (mcpMaxBytes != null && mcpMaxBytes < 16384) karate.abort()
    # 501 means the data catalog is not wired up here and 204 means it is; anything else is a failure
    Given path 'api/v2/domains/' + domain + '/data-catalog/enabled'
    When method get
    * if (responseStatus == 501) karate.log('data catalog is not enabled on this environment, skipping')
    * if (responseStatus == 501) karate.abort()
    Then status 204
    * def indexed = karate.callSingle('classpath:iomete/tests/catalog/setup/indexed-table.feature', { domain: domain })

  Scenario: describe_table returns the live partition spec and properties next to the synced columns
    The partition spec comes back as the Iceberg transforms in table order, an identity column as its
    bare name. What the live block must say follows the platform's `arrowFlightForDbExplorer` flag,
    never MCP's own answer: with it on the block is ok with both lists, with it off it says
    `feature_disabled` and carries no lists.

    # another run's sync briefly marks this run's tables deleted, so not_found is retried for about a minute
    * def describeArgs = { domain: '#(domain)', catalog: '#(indexed.catalogName)', namespace: '#(indexed.database)', table: '#(indexed.partitionedTable)' }
    * def describe = function(){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: 'describe_table', args: describeArgs, allowToolError: true }) }
    * def notFound = function(r){ return r.result.isError && r.structuredContent && r.structuredContent.code == 'error.not_found' }
    * def describeWithRetry = function(){ var r = describe(); for (var i = 0; i < 12 && notFound(r); i++) { java.lang.Thread.sleep(5000); r = describe() } return r }
    * def described = describeWithRetry()
    * if (described.result.isError) karate.fail('describe_table returned an error: ' + redact(JSON.stringify(described.structuredContent)))
    * def table = described.structuredContent
    * if (!table.live_metadata || table.live_metadata.truncated) karate.fail('describe_table lost or trimmed live_metadata, which happens when MCP_MAX_BYTES of the install is lowered; set IOMETE_MCP_MAX_BYTES to that cap and the scenario skips below 16 KiB: ' + redact(JSON.stringify(table.live_metadata)))
    * def live = table.live_metadata

    * def on = arrowFlightDbExplorerEnabled
    * match live.status == (on ? 'ok' : 'unavailable')
    * match live.freshness == '#string'
    * match live.reason == (on ? '#notpresent' : 'feature_disabled')
    * match live.partition_spec == (on ? ['days(ts)', 'bucket(4, id)', 'region'] : '#notpresent')
    * match live.properties == (on ? '#[_ > 0]' : '#notpresent')
    * def propertyNames = on ? live.properties.map(p => p.name) : ['format-version']
    * match propertyNames contains 'format-version'
    * def explicit = on ? live.properties.filter(p => p.name == 'write.format.default') : [{ name: 'write.format.default', value: 'parquet' }]
    * match explicit == [{ name: 'write.format.default', value: 'parquet' }]

    * match table.synced_freshness == '#regex .+'
    * match table.live_table_description == true
    * def columnNames = table.columns.map(c => c.name)
    * match columnNames contains only ['id', 'ts', 'region']
