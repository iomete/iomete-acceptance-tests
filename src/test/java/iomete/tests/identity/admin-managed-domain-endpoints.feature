@lock=api
Feature: An admin-managed domain offers none of a private domain's own endpoints

  Owners and domain data security policies are managed through the domain API only in a private
  domain. In an admin-managed domain those endpoints answer 404.

  Private domains arrived in 4.0.3, so the scenario skips on older platforms. It needs no private
  domain and no rollout flag. It makes the run's user an owner of the run's domain, so it also
  skips where the run does not own that domain (a given domain, for example a customer's), and
  where a domain's owners live on its bundle.

  Not tested here: creating a private domain, which every private-domain feature does through
  create-domain.feature, and the `privateDomains` flag turned off, which stays in iom-identity's
  tests because it would change a platform-wide flag under other runs.

  Background:
    * url baseUrl
    # private domains arrived in 4.0.3. Builds from main count as newer
    * if (!platformAtLeast('4.0.3')) karate.log('platform ' + platformVersion + ' predates private domains, skipping')
    * if (!platformAtLeast('4.0.3')) karate.abort()

  Scenario: the owners and data security policy endpoints answer 404 in an admin-managed domain
    The run's own domain is admin-managed. The policy API checks ownership first and refuses
    anyone else with 403, so the run's user is made an owner of that domain.

    * if (!domainOwnedByRun || domainBundleAuth) karate.log('skipping: the run does not own domain ' + domain + ', or its owners live on its bundle')
    * if (!domainOwnedByRun || domainBundleAuth) karate.abort()
    * karate.call('classpath:iomete/helpers/domain/ensure-domain-owner.feature', { domain: domain })

    Given path 'api/v1/domains', domain, 'owners'
    When method get
    Then status 404

    Given path 'api/v1/domains', domain, 'data-security', 'access-policies'
    When method get
    Then status 404
