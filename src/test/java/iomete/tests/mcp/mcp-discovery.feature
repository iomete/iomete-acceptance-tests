@lock=api
Feature: MCP server - list_catalogs and list_namespaces show what the domain may see

  An agent finds data by walking list_catalogs, then list_namespaces, then list_tables. The first
  two answer from the platform's own lists: list_catalogs from the catalogs granted to the domain,
  list_namespaces from the schema server, paged by name. Both are called as the suite's admin with
  the run's domain.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.0.0')) { karate.log('MCP ships from 4.0.0, skipping on ' + platformVersion); karate.abort() }
    * if (!mcpServerEnabled) { karate.log('MCP is off on this environment, skipping'); karate.abort() }
    # the flag turns on the server and its /mcp route together, so a wrong answer here is a fault
    Given url mcpBaseUrl
    And path 'mcp', 'version'
    When method get
    Then status 200
    And match response.service == 'iom-mcp-server'
    * url baseUrl
    * def callTool = function(name, args){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: args }).structuredContent }
    # MCP keeps a caller's domains for up to a minute (MCP_IDENTITY_CACHE_TTL), so it can refuse a run domain that is seconds old
    * def domainRefused = function(r){ var d = r.structuredContent; return r.result.isError && d && d.code == 'denied.invalid_input' && d.details && d.details.argument == 'domain' }
    * def waitForDomain = function(){ for (var i = 0; i < 15; i++) { var r = karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: 'list_catalogs', args: { domain: domain }, allowToolError: true }); if (!domainRefused(r)) return; java.lang.Thread.sleep(5000) } karate.fail('MCP still refuses domain ' + domain + ' after 75 s') }
    * waitForDomain()

  Scenario: list_catalogs shows a catalog only once it is granted to the domain
    A new catalog is granted to no domain, so the domain's list leaves it out even for the admin,
    who sees every catalog on the admin route. Granting it to the run's domain is what makes
    list_catalogs show it, with the type and classification it was created with.
    * def attempt = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def catalogName = 'karate_mcp_cat_' + runId + '_' + attempt
    * configure afterScenario = function(){ karate.call('classpath:iomete/helpers/catalog/delete-catalog.feature', { catalogName: catalogName }) }

    Given path 'api/v1/admin/spark/settings/catalogs'
    When method get
    Then status 200
    * def builtIn = response.items.find(c => c.name == 'spark_catalog')
    * match builtIn == '#notnull'
    * def lakehouseDir = builtIn.lakehouseDir.replace(/\/+$/, '') + '/' + catalogName

    Given path 'api/v1/admin/spark/settings/catalogs'
    And request { name: '#(catalogName)', description: 'iomete-api-testing-suite MCP discovery', lakehouseDir: '#(lakehouseDir)', catalogType: { type: 'iceberg', subtype: 'rest', classification: 'internal' } }
    When method post
    Then status 200

    * def catalogNames = function(){ return callTool('list_catalogs', { domain: domain }).catalogs.map(c => c.name) }
    * def before = callTool('list_catalogs', { domain: domain })
    * match before.resolved_domain.id == domain
    * match before.domain_source == 'argument'
    * match before.catalogs == '#[_ > 0]'
    * match before.catalogs[*].name !contains catalogName

    * karate.call('classpath:iomete/helpers/catalog/grant-catalog-to-domain.feature', { catalogName: catalogName, domain: domain })
    * def waitListed = function(){ for (var i = 0; i < 10; i++) { if (catalogNames().includes(catalogName)) return true; java.lang.Thread.sleep(3000) } return false }
    * if (!waitListed()) karate.fail('list_catalogs still leaves out ' + catalogName + ' 30 s after it was granted to ' + domain)
    * def after = callTool('list_catalogs', { domain: domain })
    * match after.catalogs contains { name: '#(catalogName)', description: 'iomete-api-testing-suite MCP discovery', type: 'iceberg', classification: 'internal' }

  Scenario: list_namespaces pages through spark_catalog to the run's seeded database
    MCP reads namespaces from the V2 schema routes, which are served only with the
    `arrowFlightForDbExplorer` flag on. A shared target holds hundreds of databases, so the
    scenario follows next_cursor until it meets the run's own; force_refresh goes on the first page
    only, since the server refuses it next to a cursor.
    * if (!arrowFlightDbExplorerEnabled) { karate.log('ARROW_FLIGHT_FOR_DB_EXPLORER is off, V2 schema routes are not served here, skipping'); karate.abort() }
    * def data = karate.callSingle('classpath:iomete/tests/sql/setup/test-data.feature', { domain: domain })
    * def seeded = data.database.split('.')
    * def listPage = function(cursor){ var args = { domain: domain, catalog: seeded[0], limit: 100 }; if (cursor) args.cursor = cursor; else args.force_refresh = true; return callTool('list_namespaces', args) }
    * def findSeeded =
      """
      function() {
        var cursor = null;
        for (var pages = 1; pages <= 50; pages++) {
          var page = listPage(cursor);
          var foreign = page.namespaces.filter(n => n.catalog != seeded[0]);
          if (page.catalog != seeded[0] || foreign.length > 0) karate.fail('list_namespaces answered outside ' + seeded[0] + ': ' + JSON.stringify(foreign.slice(0, 3)));
          if (page.namespaces.some(n => n.namespace == seeded[1])) return { pages: pages, page: page };
          cursor = page.pagination.next_cursor;
          if (!cursor) return { pages: pages, page: null };
        }
        karate.fail('list_namespaces still has a next page after 50 pages of ' + seeded[0]);
      }
      """
    * def found = findSeeded()
    * if (!found.page) karate.fail('list_namespaces paged through ' + seeded[0] + ' without ' + seeded[1])
    * karate.log('list_namespaces found ' + seeded[1] + ' on page ' + found.pages)
    * match found.page.resolved_domain.id == domain
    * match found.page.namespaces contains { catalog: '#(seeded[0])', namespace: '#(seeded[1])' }
