@lock=spark
Feature: SQL — a V2 query on a pre-V2 Spark image fails with an error message

  The pre-V2 image (spark:3.5.7-v3) has no HTTP event publisher and no Arrow Fetch, so the V2
  SQL API cannot run a query on it. The compute is this scenario's own, created here and deleted
  afterwards, so nothing stays running once the check is done.

  Background:
    # a whole compute for one check, so only the runs that ask for it build one; the image is
    # also not published to every registry
    * if (!includeCompat) karate.abort()
    * url baseUrl
    * def computeName = compatCompute
    * def v2QueriesPath = '/api/v2/domains/' + domain + '/sql/queries'

    # the compute goes pass or fail: a warm compute left behind holds node pool capacity
    * configure afterScenario =
      """
      function() {
        karate.call('classpath:iomete/helpers/compute/delete-compute.feature', { name: computeName });
      }
      """

  # TODO adjust the errorMessage check once iom-sql words this failure
  Scenario: V2 query on old compute — fails with clear error message
    The compute is pinned to the local data plane (dataPlaneFor in karate-config.js): a remote
    compute is warmed up through the V2 SQL API, which this image cannot serve, while a local
    one is warmed up through V1.

    * def image = imageRef('spark:3.5.7-v3')
    * def created = call read('classpath:iomete/helpers/compute/create-compute.feature') { name: '#(computeName)', image: '#(image)' }

    * def customId = java.util.UUID.randomUUID().toString()
    Given path v2QueriesPath
    And request { statement: 'SELECT 1', clusterName: '#(computeName)', queryId: '#(customId)' }
    When method post

    * configure retry = { count: 120, interval: 500 }
    Given path v2QueriesPath, customId
    And retry until ['COMPLETED', 'FAILED'].includes(response.status)
    When method get
    Then status 200
    And match response.status == 'FAILED'
    And match response.errorMessage == '#notnull'
