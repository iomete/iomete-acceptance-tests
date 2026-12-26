@ignore
Feature: Build a compute's Spark Connect address the way the console does.
  Call it with:
    karate.call('classpath:iomete/helpers/connection/spark-connect-url.feature', { computeId: '...' })
  Returns connectUrl, with {access_token} left for SparkConnectClient to fill.
  On a remote plane it is that plane's own host, as in the console.

  Scenario: fill in the connection string the compute advertises
    Given url baseUrl
    And path 'api/v2/domains/' + domain + '/compute', computeId
    When method get
    Then status 200
    * def endpoints = response.endpoints

    Given url baseUrl
    And path 'api/v1/user'
    When method get
    Then status 200
    * def username = response.username

    # the console's recipe: {host} is the public host and port, then TLS, the user and the token
    * def ssl = baseUrl.startsWith('https')
    * def authority = baseUrl.replace(/^https?:\/\//, '').split('/')[0]
    * def defaultPort = ssl ? ':443' : ':80'
    * def host = endpoints.resolvedHost ? endpoints.resolvedHost + defaultPort : (authority.indexOf(':') > 0 ? authority : authority + defaultPort)
    * def connectUrl = endpoints.sparkConnect.replace('{host}', host) + (ssl ? ';use_ssl=true' : '') + ';user_id=' + username + ';api_token={access_token}'
