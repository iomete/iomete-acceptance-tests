@lock=api
Feature: Model Gateway metrics stay inside the cluster

  The gateway serves Prometheus metrics (the `model_gateway_` families) at `/metrics`, on the same
  port as its `/llm-gateway/v1/...` routes, for the cluster's scraper. Only the public host's routing
  keeps that path off the public host, and it must not expose the metrics any other way either, for
  example through the `/llm-gateway/...` routes that do reach the gateway. Only a live host shows
  what the deployed platform answers, so these scenarios ask for the paths a caller could try, with
  and, for the gateway's own path, with and without a credential.

  They only read, so they need no platform changes. The refusals hold wherever the gateway runs
  (4.0.2 and later), whether or not the metrics route exists yet, so the feature takes the gateway's
  own gate and skips where the AI services are not enabled, as the other Model Gateway features do.

  Background:
    * if (!platformAtLeast('4.0.2')) karate.log('platform ' + platformVersion + ' predates the Model Gateway, skipping')
    * if (!platformAtLeast('4.0.2')) karate.abort()
    * url baseUrl
    * if (!aiServicesEnabled()) karate.log('AI services are not enabled on this target, skipping')
    * if (!aiServicesEnabled()) karate.abort()

    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * def metricsFamily = 'model_gateway_'
    # the body as text, whatever it is (the console's catch-all answers HTML)
    * def bodyText = function() { return karate.toString(karate.get('response')); }

  Scenario: the gateway's own metrics path under /llm-gateway answers 404, with and without a credential
    The public host routes everything under `/llm-gateway` to the gateway, which serves no such path.
    A 404 for the admin too shows that a credential does not open it.

    * configure headers = {}
    Given path 'llm-gateway/metrics'
    When method get
    Then status 404
    And assert bodyText().indexOf(metricsFamily) < 0

    * configure headers = adminHeaders
    Given path 'llm-gateway/metrics'
    When method get
    Then status 404
    And assert bodyText().indexOf(metricsFamily) < 0

  Scenario: /metrics and /ai-services/metrics on the public host carry none of the gateway's metrics
    Another service may answer `/metrics` on a host, so the check is on the body: no
    `model_gateway_` text. The public host does not look at a credential for these paths, so one
    unauthenticated request each is enough.

    * configure headers = {}
    Given path 'metrics'
    When method get
    Then assert bodyText().indexOf(metricsFamily) < 0

    Given path 'ai-services/metrics'
    When method get
    Then assert bodyText().indexOf(metricsFamily) < 0
