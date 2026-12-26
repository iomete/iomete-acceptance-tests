@lock=doris
Feature: Interactive SQL (Doris) client connection, the compute answers over Arrow Flight with the connection string it advertises

  Skips unless the platform turns Interactive SQL computes on (the dorisComputes flag, off by
  default). Arrow Flight is the only protocol a Doris compute publishes, so it is not gated on the
  arrowFlightConnection flag, which is about Spark computes.

  Background:
    * if (!dorisComputesEnabled) { karate.log('Interactive SQL (Doris) computes are off on this platform (dorisComputes flag), skipping'); karate.abort() }
    * url baseUrl
    * def doris = karate.callSingle('classpath:iomete/tests/sql/setup/doris-compute.feature', { domain: domain })

  Scenario: the Arrow Flight SQL connection string runs a query and rejects a bad token
    Given path 'api/v2/domains/' + domain + '/compute', doris.computeId
    When method get
    Then status 200
    * def endpoints = response.endpoints
    * match endpoints.jdbc == ''
    * match endpoints.sparkConnect == ''

    # the connection is the Doris user's, since Doris refuses the name admin; its id is read as itself
    * def dorisUser = karate.callSingle('classpath:iomete/tests/sql/setup/doris-user.feature', { domain: domain })
    # a step-level header does not replace the admin's configured one, so switch the configured headers
    * configure headers = { 'X-API-Token': '#(dorisUser.userToken)', Authorization: '#("Bearer " + dorisUser.userToken)' }
    Given path 'api/v1/user'
    When method get
    Then status 200
    * def userId = response.id
    * configure headers = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * if (userId == 'admin') karate.fail('the user lookup answered as admin, not as ' + dorisUser.user)

    * def JdbcClient = Java.type('iomete.helpers.connection.JdbcClient')
    * def flightHost = endpoints.resolvedHost ? endpoints.resolvedHost + (gatewaySsl ? ':443' : ':80') : gatewayHostPort
    * def flightUrl = endpoints.arrowFlightJdbc.replace('{host}', flightHost) + '&useEncryption=' + gatewaySsl
    * def rows = JdbcClient.query(flightUrl, userId, dorisUser.userToken, 'SELECT 1 AS one')
    * match rows == [{ one: 1 }]

    # the gRPC status is what tells an authentication failure apart from any other
    * def rejected = JdbcClient.failure(flightUrl, userId, 'karate-not-a-token', 'SELECT 1 AS one')
    * if (rejected == null || !/UNAUTHENTICATED|PERMISSION_DENIED/.test(rejected)) karate.fail('bad token was not rejected as unauthenticated: ' + rejected)
