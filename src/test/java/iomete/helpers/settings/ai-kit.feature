@ignore
Feature: Find out whether the target runs the AI kit.
  The AI kit is optional, and its version endpoint exists only where it is deployed.
  Where it is not, the endpoint answers 404, or 200 with the console's HTML page when the
  console's catch-all serves the path. Call it once per run with:
    karate.callSingle('classpath:iomete/helpers/settings/ai-kit.feature', { baseUrl: baseUrl })
  Returns:
    status   the HTTP status of `ai-kit/version`
    enabled  false on a 404 or a 200 HTML page, true otherwise
    service  the `service` field of a 200 JSON answer, null otherwise

  Scenario: read the AI kit version endpoint
    Given url baseUrl
    And path 'ai-kit/version'
    When method get
    # no assertion: the feature that gates on it decides what a wrong answer means
    * def status = responseStatus
    * def contentType = karate.response.header('content-type') || ''
    # an outage's 502 or 503 still counts as deployed: the MCP server reads the same chart value as the kit,
    # so it keeps listing the kit's tools while the kit is down, and they are still compared
    * def enabled = status != 404 && !(status == 200 && contentType.indexOf('text/html') >= 0)
    * def service = status == 200 && contentType.indexOf('json') >= 0 ? response.service : null
    * karate.log('AI kit version endpoint: ' + status + ' ' + contentType)
