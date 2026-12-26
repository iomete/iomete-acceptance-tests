@ignore
Feature: Delete a compute by name.
  Cleanup helper for tests that created their own compute — call it with:
    karate.call('classpath:iomete/helpers/compute/delete-compute.feature', { name: 'my-compute' })
  Does nothing if the compute does not exist. The listing shows Spark computes unless asked for
  another engine, so a Doris compute is deleted with { name: '...', engine: 'DORIS' }. A Doris
  delete does not stop the compute and is refused (409) until its pods have drained, which takes
  minutes, so the helper stops it first and sends the delete again until it goes through.

  Scenario: find the compute and delete it
    * def computePath = 'api/v2/domains/' + domain + '/compute'
    * def engine = karate.get('engine')

    Given url baseUrl
    And path computePath
    # '##' leaves the parameter out when no engine was given
    And params { engine: '##(engine)' }
    # this listing is not paginated and returns every compute (the paginated one is /list/paginated)
    When method get
    Then status 200
    * def compute = response.items.find(c => c.name == name)
    * if (!compute) karate.abort()

    * def deleteDoris =
      """
      function() {
        var base = baseUrl + '/' + computePath + '/' + compute.id;
        var headers = { 'X-API-Token': token, Authorization: 'Bearer ' + token };
        // a stop on a compute that is already stopped is refused, which is fine here
        karate.http(base + '/stop').headers(headers).post({});
        var deadline = java.lang.System.currentTimeMillis() + 10 * 60 * 1000;
        var r = karate.http(base).headers(headers).delete();
        while (r.status == 409 && java.lang.System.currentTimeMillis() < deadline) {
          java.lang.Thread.sleep(10000);
          r = karate.http(base).headers(headers).delete();
        }
        return r.status;
      }
      """
    * def dorisDeleteStatus = engine == 'DORIS' ? deleteDoris() : null
    * url baseUrl
    * if (engine == 'DORIS' && dorisDeleteStatus != 204) karate.fail('deleting Doris compute ' + name + ' answered ' + dorisDeleteStatus)
    * if (engine == 'DORIS') karate.abort()

    Given url baseUrl
    And path computePath, compute.id
    When method delete
    Then status 204
