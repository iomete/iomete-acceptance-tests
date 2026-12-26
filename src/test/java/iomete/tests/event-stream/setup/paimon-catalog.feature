@ignore
Feature: Give the run's domain the catalog Paimon tables live in — invoked via karate.callSingle.
  Event streams open the catalog named `iomete`, and only that one, with Paimon. Only a domain the
  run created is granted it; helpers/cleanup-run-fixtures.feature takes the grant back.
  Returns: available (false where Paimon is off or the domain has no such catalog).

  Scenario: find the catalog, and grant it to the run's domain
    * def available = false
    * if (!paimonEnabled) karate.abort()

    * def permissionsPath = 'api/v1/admin/spark/settings/catalogs/iomete/permissions'
    Given url baseUrl
    And path 'api/v1/admin/spark/settings/catalogs'
    When method get
    Then status 200
    * if (!response.items.some(c => c.name == 'iomete')) karate.abort()

    Given url baseUrl
    And path permissionsPath
    When method get
    Then status 200
    * def granted = response.includes(domain)
    * def available = granted || domainOwnedByRun
    * if (granted || !domainOwnedByRun) karate.abort()

    * karate.call('classpath:iomete/helpers/catalog/grant-catalog-to-domain.feature', { catalogName: 'iomete', domain: domain })
    # two 10s caches keep a domain's catalogs, so a stream deployed sooner could miss it
    * eval java.lang.Thread.sleep(25000)
