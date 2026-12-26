@lock=api
Feature: AI kit agents API - the gateway route, the caller check, body validation and CORS

  iom-gateway sends `/agents/v1` and everything below it to the AI kit, and nothing else under
  `/agents`. The kit checks the caller and the request body itself, and nginx answers the CORS
  preflight. The gateway's own tests run nginx against a stub, so only a deployed platform shows
  the route reaches the real kit.

  Background:
    * if (!platformAtLeast('4.2.0')) { karate.log('platform ' + platformVersion + ' predates the agents API\'s camelCase names (runId, toolCalls), skipping'); karate.abort() }
    * url baseUrl
    * def aiKit = karate.callSingle('classpath:iomete/helpers/settings/ai-kit.feature', { baseUrl: baseUrl })
    * if (!aiKit.enabled) { karate.log('the AI kit is not deployed on this target, skipping'); karate.abort() }
    * read('classpath:iomete/helpers/settings/fail-unless-ai-kit.js')(aiKit)

  Scenario: agents/v1 reaches the kit, which checks the caller and the body; the rest of /agents stays with the console
    The preflight and the runs name an agent id no agent has: nginx answers the preflight before
    the kit, and the kit refuses a malformed body before it looks the agent up.

    * configure headers = {}
    * configure cookies = null
    Given path 'agents/v1'
    When method get
    Then status 401
    And match response.errorCode == 'UNAUTHORIZED'

    * configure headers = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    Given path 'agents/v1'
    And header Accept = 'application/json'
    When method get
    Then status 200
    And match response == '#array'

    * def origin = baseUrl.match(/^https?:\/\/[^\/]+/)[0]
    Given path 'agents/v1', 'karate-no-agent', 'runs'
    And header Origin = origin
    And header Access-Control-Request-Method = 'POST'
    When method options
    Then status 204
    And match karate.response.header('access-control-allow-origin') == '#? _ == origin || _ == "*"'

    Given path 'agents/v1', 'karate-no-agent', 'runs'
    And request { input: 'hi' }
    When method post
    Then status 400
    And match response.errorCode == 'BAD_INPUT'

    # the kit refuses a domain the admin is not yet a member of, which a run domain is for its first seconds
    * configure retry = { count: 12, interval: 2500 }
    Given path 'agents/v1', 'karate-no-agent', 'runs'
    And request { domain: '#(domain)', params: {} }
    And retry until responseStatus != 403
    When method post
    Then status 404
    And match response.errorCode == 'NOT_FOUND'

    # the console's catch-all answers 200 with its HTML page for paths nothing else routes
    Given path 'agents'
    And header Accept = 'application/json'
    When method get
    Then status 200
    And match karate.response.header('content-type') contains 'text/html'

    Given path 'agents/v1-admin'
    And header Accept = 'application/json'
    When method get
    Then status 200
    And match karate.response.header('content-type') contains 'text/html'
