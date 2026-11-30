@ignore
Feature: Tell whether a domain has a namespace (plumbing).
  Lets ensure-domain.feature check an assign really landed, since a 409 can mean a private
  domain holds the namespace. Call it with:
    karate.call('classpath:iomete/helpers/domain/domain-has-namespace.feature', { domain: 'karate' })
  Returns:
    hasNamespace  true when the domain has a namespace other than iomete-system

  Scenario: list the domain's namespaces
    Given url baseUrl
    And path 'api/v1/domains', domain, 'namespaces'
    When method get
    Then status 200
    * def hasNamespace = response.filter(n => n != 'iomete-system').length > 0
