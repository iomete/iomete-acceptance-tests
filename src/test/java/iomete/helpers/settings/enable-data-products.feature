@ignore
Feature: Whether data products are on for this target, turning their rollout flag on where allowed (helper).
  Usage: karate.callSingle('classpath:iomete/helpers/settings/enable-data-products.feature')
  Returns enabled. Every data product call answers 404 while the `dataProducts` rollout flag is off,
  its default. Where platform-wide changes are allowed the flag is turned on with a global override
  and left on, since an overlapping run may be using it. Otherwise enabled is false and the caller skips.

  Scenario: ask for the products, turn the flag on where allowed
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * def productsStatus = function() { return karate.http(baseUrl + '/api/v1/admin/data-products').headers(adminHeaders).get().status }
    * def before = productsStatus()
    * if (before != 200 && before != 404) karate.fail('unexpected answer listing the data products: ' + before)
    * def enabled = before == 200
    * if (!enabled && !platformChangesAllowed()) karate.log('data products are off, and IOMETE_ALLOW_PLATFORM_CHANGES is not true, so they are not turned on')
    * if (enabled || !platformChangesAllowed()) karate.abort()

    Given url baseUrl
    And path 'api/v1/admin/feature-flags/dataProducts/overrides'
    And request { scopeType: 'GLOBAL', enabled: true, notes: 'Turned on by the API test suite' }
    When method post
    Then status 200

    # services cache the flag for a moment
    * configure headers = adminHeaders
    * configure retry = { count: 30, interval: 2000 }
    Given url baseUrl
    And path 'api/v1/admin/data-products'
    And retry until responseStatus == 200
    When method get
    * def enabled = true
