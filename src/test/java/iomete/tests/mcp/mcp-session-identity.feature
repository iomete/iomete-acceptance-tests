@lock=api
Feature: MCP server - what a client reads before and right after it signs in

  Before sign-in a client reads two public documents: the protected-resource metadata, which names
  where to sign in, and that authorization server's metadata, which names its endpoints. Signed in,
  an agent's first calls are server_info and whoami. Signing in itself (register, authorize, token)
  is covered by the server's own tests.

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

  Scenario: /mcp/version, server_info and whoami name the deployed build and the signed-in user
    whoami answers from the platform's GET /api/v1/user, read here too, and the server caches it
    for up to a minute, so the run's new domain can take that long to show. /mcp/version answers
    without credentials, so anyone can tell which build is deployed; server_info adds the commit
    as build when the image carries one.

    * def callTool = function(name){ return karate.call('classpath:iomete/helpers/mcp/call-tool.feature', { name: name, args: {} }) }
    * def serverInfo = callTool('server_info').structuredContent
    * match serverInfo contains { name: 'IOMETE MCP Server', version: '#string', required_config_loaded: true, authenticated: true, build: '##string' }

    * configure retry = { count: 12, interval: 5000 }
    Given path 'api/v1/user'
    And retry until responseStatus == 200 && response.domains.some(d => d.id == domain)
    When method get
    * def platformUser = response
    * def runDomain = platformUser.domains.find(d => d.id == domain)

    * def whoamiWithRunDomain =
      """
      function() {
        var last = null;
        for (var i = 0; i < 30; i++) {
          last = callTool('whoami').structuredContent;
          if (last.domains.some(d => d.id == domain)) return last;
          java.lang.Thread.sleep(3000);
        }
        karate.fail('whoami still does not list the run\'s domain ' + domain + ' after 90 s, it lists: ' + JSON.stringify(last.domains.map(d => d.id)));
      }
      """
    * def whoami = whoamiWithRunDomain()
    # the server reports a missing email or full name as an empty string
    * def expectedUser = ({ id: platformUser.id, username: platformUser.username, email: platformUser.email || '', full_name: platformUser.fullName || '' })
    * match whoami contains expectedUser
    * def listedRunDomain = whoami.domains.find(d => d.id == domain)
    * match listedRunDomain contains { id: '#(domain)', name: '#(runDomain.name)' }

    * configure headers = null
    * configure cookies = null
    Given url mcpBaseUrl
    And path 'mcp', 'version'
    When method get
    Then status 200
    And match response contains { service: 'iom-mcp-server', version: '#(serverInfo.version)' }

  Scenario: a client finds where to sign in from the two discovery documents, without credentials
    The server publishes them only when it knows its public address (MCP_PUBLIC_URL), which the
    chart always sets, and the second only while the server signs users in itself (the chart's
    services.mcpServer.embeddedAS, on by default). Each must name the address the client read it
    from (RFC 9728, RFC 8414), or MCP clients refuse it.

    * def sameEndpoint = read('classpath:iomete/helpers/mcp/same-endpoint.js')
    * def separateServer = !sameEndpoint(mcpBaseUrl, baseUrl)
    * def originOf = function(u){ var uri = java.net.URI.create(u); return uri.getScheme() + '://' + uri.getRawAuthority() }
    * def inCi = java.lang.System.getenv('GITHUB_ACTIONS') == 'true'
    * def stop = function(reason) { if (inCi) karate.fail(reason); karate.log(reason, '- skipping'); karate.abort() }
    * configure headers = null
    * configure cookies = null

    Given url mcpBaseUrl
    And path '.well-known', 'oauth-protected-resource', 'mcp'
    When method get
    * if (separateServer && responseStatus == 404) karate.log('the server at ' + mcpBaseUrl + ' has no MCP_PUBLIC_URL, so it publishes no discovery documents, skipping')
    * if (separateServer && responseStatus == 404) karate.abort()
    Then status 200
    And match header Content-Type contains 'application/json'
    And match response contains { resource: '#string', authorization_servers: '#[_ > 0] #string', scopes_supported: '#[_ > 0] #string' }
    And match response.bearer_methods_supported contains 'header'
    * if (!sameEndpoint(response.resource, mcpBaseUrl + '/mcp')) karate.fail('the protected-resource metadata names ' + response.resource + ', not ' + mcpBaseUrl + '/mcp, where it was read')

    * def ownServers = response.authorization_servers.filter(s => sameEndpoint(originOf(s), mcpBaseUrl))
    * if (ownServers.length == 0) stop('the server sends clients to another authorization server (' + JSON.stringify(response.authorization_servers) + '), so it publishes no authorization server document of its own')
    * if (ownServers.length != 1 || !sameEndpoint(ownServers[0], mcpBaseUrl)) karate.fail('the protected-resource metadata names ' + JSON.stringify(ownServers) + ' on this host, expected one entry for ' + mcpBaseUrl + '/')
    * def issuer = ownServers[0]
    * def scopes = response.scopes_supported

    Given url mcpBaseUrl
    And path '.well-known', 'oauth-authorization-server'
    When method get
    Then status 200
    And match header Content-Type contains 'application/json'
    And match response contains { issuer: '#(issuer)', authorization_endpoint: '#string', token_endpoint: '#string', registration_endpoint: '#string', scopes_supported: '#(scopes)' }
    * def expectedPaths = { authorization_endpoint: 'authorize', token_endpoint: 'token', registration_endpoint: 'register' }
    * def wrongEndpoints = Object.keys(expectedPaths).filter(k => !sameEndpoint(response[k], mcpBaseUrl + '/mcp/' + expectedPaths[k])).map(k => k + ' = ' + response[k])
    * match wrongEndpoints == []
    # MCP clients sign in with the authorization code flow and must refuse a server without S256 PKCE
    And match response.response_types_supported contains 'code'
    And match response.grant_types_supported contains 'authorization_code'
    And match response.code_challenge_methods_supported contains 'S256'
