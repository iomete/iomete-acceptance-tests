@lock=sql
Feature: SQL, the storage folder of an admin-managed domain's query results

  A private domain's results are kept in a folder of the domain's own, which
  tests/catalog/private-domain-results-and-shared-catalog.feature checks. Every other domain keeps
  using the shared folder, and this is that side.

  Background:
    * url baseUrl
    * def sqlCompute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    # a remote plane keeps results in its own storage, which the storage browser may not reach
    * if (isRemotePlane(sqlCompute.computeDataPlane)) karate.log('compute ' + sqlCompute.computeName + ' is on remote data plane ' + sqlCompute.computeDataPlane + ', skipping')
    * if (isRemotePlane(sqlCompute.computeDataPlane)) karate.abort()

  Scenario: a large result is fetched and exported in full, and is stored in the shared results folder
    The run's own domain is admin-managed. The result's files are under `arrow-fetch/<query id>/`,
    and there are none in a folder named after the domain.

    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * def stored = call read('classpath:iomete/helpers/query/large-result-folders.feature') { queryDomain: '#(domain)', computeName: '#(sqlCompute.computeName)', queryHeaders: '#(adminHeaders)' }
    * if (!stored.listable) karate.log('not checking the folder: the platform storage cannot be listed')
    * if (!stored.listable) karate.abort()
    * match stored.sharedFiles == '#[_ > 0]'
    * match stored.domainFiles == []
