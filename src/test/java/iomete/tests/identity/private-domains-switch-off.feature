@lock=api
Feature: Private domains switched off, none can be created

  Where an install has private domains switched off, creating one is refused. Existing private
  domains stay enforced either way, which iom-identity's tests cover: the switch is an install
  value from 4.1.0 that no API turns off. Runs only where the switch is off (dev, release, a
  customer install), and skips before 4.1.0.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.1.0')) karate.log('platform ' + platformVersion + ' predates the private domain switch, skipping')
    * if (!platformAtLeast('4.1.0')) karate.abort()

  Scenario: creating a private domain is refused while the switch is off
    No domain is made, so the id stays free; the teardown only removes one the platform created
    anyway.

    * def privateDomainsFlag = karate.callSingle('classpath:iomete/helpers/settings/enable-private-domains.feature')
    * if (privateDomainsFlag.enabled) karate.log('private domains are switched on here, skipping')
    * if (privateDomainsFlag.enabled) karate.abort()

    Given path 'api/v1/user'
    When method get
    Then status 200
    * def owner = response.username
    * def privateDomain = 'karate-priv-' + runId + '-' + java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * configure afterScenario = function() { karate.call('classpath:iomete/helpers/domain/delete-domain.feature', { domain: privateDomain }) }

    Given path 'api/v2/admin/domains'
    And request { id: '#(privateDomain)', name: '#(privateDomain)', owner: { id: '#(owner)', type: 'USER' }, isPrivate: true }
    When method post
    Then status 400
    And match response == { status: 400, errorCode: 'BAD_INPUT', errorMessage: 'Private domains cannot be created: the feature is not enabled.' }
