@ignore
Feature: Run a query with a large result, fetch and export all of it, and list the folders it can be stored in (helper).
  A compute writes each result to object storage: a private domain's to a folder of the domain's own
  (4.2.0+), every other domain's to the shared one. The platform reads a result back from either, so a
  fetch that works does not tell which was used, and no query endpoint says. The storage browser does:
  it lists the platform's own bucket through `spark_catalog`, read here as the admin in the run's domain.
  Both folders are always listed, so a caller checks the one that holds the result and the one that must not.
  The compute must be on the local plane, and able to run queries already.
  Call it with:
    karate.call('classpath:iomete/helpers/query/large-result-folders.feature',
                { queryDomain: d, computeName: c, queryHeaders: h })
  Returns:
    queryId        the query's id
    listable       false when the platform's storage is not S3, which the browser cannot list
    sharedFiles    the result's files under arrow-fetch/<query id>/, null when not listable
    domainFiles    the result's files under domain-results/<domain>/<query id>/, null when not listable

  Scenario: submit, fetch, export, then list both folders
    # well over the 100 rows stored by default, and under the platform's cap of 10000
    * def rowCount = 5000
    * def queriesPath = 'api/v2/domains/' + queryDomain + '/sql/queries'
    * def sharedFiles = null
    * def domainFiles = null

    * configure headers = queryHeaders
    # 100 rows are stored unless the submit asks for more
    * def statement = 'SELECT id FROM range(' + rowCount + ') ORDER BY id'
    * def submitted = call read('classpath:iomete/helpers/query/submit-query-v2.feature') { domain: '#(queryDomain)', computeName: '#(computeName)', statement: '#(statement)', limit: '#(rowCount)' }
    * def queryId = submitted.queryId

    * configure retry = { count: 360, interval: 500 }
    Given url baseUrl
    And path queriesPath, queryId
    And retry until ['COMPLETED', 'FAILED', 'CANCELLED'].includes(response.status)
    When method get
    Then status 200
    * if (response.status != 'COMPLETED') karate.fail('query ' + queryId + ' ended ' + response.status + ': ' + (response.errorMessage || 'no message'))

    # every row comes back, in order. Counted in JS, so a failure does not print 5000 values
    * def inOrder = function(ids) { return ids.length == rowCount && ids.every((id, i) => id == i) }
    Given path queriesPath, queryId, 'result'
    When method get
    Then status 200
    And match response.dataCount == rowCount
    * if (!inOrder(response.values)) karate.fail('the fetched result does not hold the ids 0 to ' + (rowCount - 1) + ' in order')

    Given path queriesPath, queryId, 'result', 'export', 'csv'
    # the endpoint produces text/csv, so an error would not be rendered as JSON without this
    And header Accept = 'text/csv, application/json'
    When method get
    Then status 200
    # a UTF-8 BOM, the header line, then one line per row
    * def lines = ('' + response).replace('\uFEFF', '').trim().split(/\r?\n/)
    * match lines[0] == 'id'
    * if (!inOrder(lines.slice(1))) karate.fail('the CSV export does not hold the ids 0 to ' + (rowCount - 1) + ' in order, it has ' + (lines.length - 1) + ' row(s)')

    # results are kept in the platform's own bucket, where spark_catalog lives too
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * configure headers = adminHeaders
    Given path 'api/v1/admin/spark/settings/catalogs'
    When method get
    Then status 200
    * def platformDir = response.items.find(c => c.name == 'spark_catalog').lakehouseDir
    * def listable = /^s3a?:\/\//.test(platformDir)
    * if (!listable) karate.log('the platform keeps its data in ' + platformDir + ', not on S3, so the storage browser cannot show where the result is')
    * if (!listable) karate.abort()
    * def bucket = platformDir.replace(/^s3a?:\/\//, '').split('/')[0]
    * def filesUnder =
      """
      function(folder) {
        var r = karate.http(baseUrl + '/api/v1/domains/' + domain + '/s3-browser/spark_catalog/list?bucket=' + bucket + '&prefix=' + folder).headers(adminHeaders).get();
        if (r.status != 200) karate.fail('listing ' + folder + ' answered ' + r.status + ' ' + karate.toString(r.body));
        return r.body.files.filter(f => f.size > 0).map(f => f.key);
      }
      """
    * def sharedFiles = filesUnder('iomete-assets/arrow-fetch/' + queryId + '/')
    * def domainFiles = filesUnder('iomete-assets/domain-results/' + queryDomain + '/' + queryId + '/')
    * url baseUrl
