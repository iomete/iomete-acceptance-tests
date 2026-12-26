@ignore
Feature: Find out which AI kit agents the MCP server lists a tool for.
  Reads the kit's agent list as the calling token. The server lists an agent's tool while its
  entry is enabled or its reasonCode is gateway_unanswered; a 401, 403 or 404 means no agent;
  any other answer settles nothing and the server keeps the tool. Call it with karate.call, not
  karate.callSingle, which hands the first caller's answer to every token:
    karate.call('classpath:iomete/helpers/settings/ai-kit-agents.feature', { baseUrl: baseUrl })
  Returns:
    status    the HTTP status of `agents/v1`
    answered  true for a 200 JSON list, a 401, 403 or 404
    agents    the list on a 200, [] on a 401, 403 or 404, null otherwise
    offered   the offered agent ids, null when answered is false

  Scenario: read the AI kit agent list
    Given url baseUrl
    And path 'agents/v1'
    And header Accept = 'application/json'
    When method get
    # no assertion: the feature that gates on it decides what a wrong answer means
    * def status = responseStatus
    * def refused = status == 401 || status == 403 || status == 404
    * def listed = status == 200 && karate.typeOf(response) == 'list'
    * def answered = refused || listed
    * def agents = listed ? response : refused ? [] : null
    * def offered = answered ? agents.filter(a => a != null && (a.enabled === true || a.reasonCode == 'gateway_unanswered')).map(a => a.id) : null
    * karate.log('AI kit agents: ' + status + ' offered ' + JSON.stringify(offered))
