@lock=spark
Feature: Interactive SQL (Doris) compute lifecycle, a session default survives an update and a restart

  Skips unless the platform turns Interactive SQL computes on (the dorisComputes flag, off by
  default). It brings its own compute and removes it afterwards. A session default is checked by
  what a new session reports, not by the stored configuration.

  Background:
    * if (!dorisComputesEnabled) { karate.log('Interactive SQL (Doris) computes are off on this platform (dorisComputes flag), skipping'); karate.abort() }
    * url baseUrl
    * def computeName = 'karate-doris-life-' + runId
    * def computePath = 'api/v2/domains/' + domain + '/compute'
    # a compute is reused as-is once it exists, so drop one an earlier attempt left behind
    * def cleared = call read('classpath:iomete/helpers/compute/delete-compute.feature') { name: '#(computeName)', engine: 'DORIS' }
    * configure afterScenario = function() { karate.call('classpath:iomete/helpers/compute/delete-compute.feature', { name: computeName, engine: 'DORIS' }) }
    # queries run as the Doris user, since Doris refuses the name admin
    * def dorisUser = karate.callSingle('classpath:iomete/tests/sql/setup/doris-user.feature', { domain: domain })
    * def queryTimeout =
      """
      function() {
        var o = karate.call('classpath:iomete/helpers/query/run-doris-query.feature', { domain: domain, userToken: dorisUser.userToken, computeName: computeName, statement: "SHOW VARIABLES LIKE 'query_timeout'" });
        if (o.status != 'COMPLETED') karate.fail('SHOW VARIABLES ended ' + o.status + ' (submit ' + o.submitStatus + ', result ' + o.resultStatus + ')');
        // one row, flattened: Variable_name, Value, then Doris's own extra columns
        return o.result.values[1] + '';
      }
      """

  Scenario: a Doris compute is listed apart from Spark, shows its pods and logs, and keeps a changed session default after a restart
    * def created = call read('classpath:iomete/helpers/compute/create-doris-compute.feature') { name: '#(computeName)', engineConfig: { sessionDefaults: { query_timeout: 120 } } }
    * match queryTimeout() == '120'

    # the default listing is Spark's; Doris computes are listed when asked for
    Given path computePath
    When method get
    Then status 200
    * match response.items[*].name !contains computeName
    Given path computePath
    And param engine = 'DORIS'
    When method get
    Then status 200
    * match response.items contains deep { name: '#(computeName)', engine: 'DORIS' }

    # one frontend and one backend pod, and the frontend's log is readable
    Given path computePath, created.computeId, 'instances'
    When method get
    Then status 200
    * def fe = response.find(p => p.name.includes(computeName + '-fe-'))
    * def be = response.find(p => p.name.includes(computeName + '-be-'))
    * match fe contains { status: 'Running' }
    * match be contains { status: 'Running' }
    Given path computePath, created.computeId, 'instances', fe.name, 'logs'
    And param range = '15m'
    When method get
    Then status 200

    Given path computePath, created.computeId, 'stop'
    When method post
    Then assert responseStatus >= 200 && responseStatus < 300
    * configure retry = { count: 30, interval: 10000 }
    Given path computePath, created.computeId
    And retry until response.driverStatus == 'STOPPED'
    When method get
    Then status 200

    # a PUT replaces the whole spec, so it sends back what GET returned; fe and be keep their shape,
    # and only the session defaults change
    * def current = response
    * def updateRequest =
      """
      {
        namespace: '#(current.namespace)',
        nodeTypes: '#(current.nodeTypes)',
        autoScale: '#(current.autoScale)',
        resourceTags: '##(current.resourceTags)',
        engineConfig: { sessionDefaults: { query_timeout: 240 } }
      }
      """
    Given path computePath, created.computeId
    And request updateRequest
    When method put
    Then status 200

    # the helper is get-or-create, so it starts the stopped compute and waits until it answers SQL
    * def restarted = call read('classpath:iomete/helpers/compute/create-doris-compute.feature') { name: '#(computeName)' }
    * match queryTimeout() == '240'
