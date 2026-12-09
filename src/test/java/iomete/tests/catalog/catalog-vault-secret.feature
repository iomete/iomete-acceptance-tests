@lock=api
Feature: Catalog secrets from Vault, a catalog reads its secret key from the domain's Vault

  One journey: a catalog owned by the run's domain points its secret key at the test secret in
  the domain's Vault. The catalog stores only the reference, and the secret status check reads
  the key the way a compute would, so a readable status proves the read from iom-core through
  iom-cluster to Vault.

  Needs the same test Vault as vault-config.feature, so it skips unless IOMETE_VAULT_ADDRESS,
  IOMETE_VAULT_TOKEN, IOMETE_VAULT_SECRET_PATH and IOMETE_VAULT_SECRET_KEY are set. Skips too
  on platforms before 4.1.1 and where the secretsV2 flag is off.

  Not tested here (covered by iom-core's and iom-cluster's own tests): encryption at rest,
  refused references (flag off, no owner domain, another domain's Vault, an unreadable key),
  key rotation and Vault outages.

  Background:
    * url baseUrl
    * if (!platformAtLeast('4.1.1')) karate.log('platform ' + platformVersion + ' predates catalog secret references, skipping')
    * if (!platformAtLeast('4.1.1')) karate.abort()

    * def env = function(name, fallback){ return java.lang.System.getenv(name) || fallback }
    * def vaultAddr = env('IOMETE_VAULT_ADDRESS', null)
    * def vaultToken = env('IOMETE_VAULT_TOKEN', null)
    * def vaultPath = env('IOMETE_VAULT_SECRET_PATH', null)
    * def vaultKey = env('IOMETE_VAULT_SECRET_KEY', null)
    * def settings = ({ IOMETE_VAULT_ADDRESS: vaultAddr, IOMETE_VAULT_TOKEN: vaultToken, IOMETE_VAULT_SECRET_PATH: vaultPath, IOMETE_VAULT_SECRET_KEY: vaultKey })
    * def missing = Object.keys(settings).filter(k => !settings[k])
    * if (missing.length > 0) karate.log('no test Vault configured, missing:', missing.join(', '), '- skipping')
    * if (missing.length > 0) karate.abort()

    # a global override wins over the install's value
    * def override = karate.call('classpath:iomete/helpers/settings/rollout-flags.feature', { baseUrl: baseUrl }).flags.secretsV2
    * def installOn = karate.callSingle('classpath:iomete/helpers/settings/feature-flags.feature', { baseUrl: baseUrl }).flags.secretsV2 == true
    * def secretsV2On = override == null ? installOn : override == true
    # CI targets have the flag on, so there it is lost coverage, not a skip
    * if (!secretsV2On && java.lang.System.getenv('GITHUB_ACTIONS') == 'true') karate.fail('the secretsV2 flag is off on this target, so catalogs cannot use Vault keys')
    * if (!secretsV2On) karate.log('the secretsV2 flag is off, skipping')
    * if (!secretsV2On) karate.abort()

    * def catalogsPath = 'api/v1/admin/spark/settings/catalogs'
    * def domainCatalogsPath = 'api/v1/domains/' + domain + '/spark/settings/catalogs'
    * def configsPath = 'api/v1/domains/' + domain + '/vault-configs'
    # per attempt: a deleted catalog's name stays cached, and a retry runs under the same run id
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def catalogName = 'karate_vault_secret_' + runId + '_' + suffix
    * def configName = 'karate-catalog-vault-' + runId + '-' + suffix

    # the catalog first, since it points at the Vault config. Every step runs, and one failure fails the run.
    * configure afterScenario =
      """
      function() {
        var errors = [];
        var step = function(label, fn) { try { fn(); } catch (e) { errors.push(label + ': ' + e); } };
        step('catalog', function() { karate.call('classpath:iomete/helpers/catalog/delete-catalog.feature', { catalogName: catalogName }); });
        step('vault config', function() { karate.call('classpath:iomete/helpers/secret/delete-vault-config.feature', { name: configName }); });
        if (errors.length > 0) karate.fail('teardown left state behind: ' + errors.join('; '));
      }
      """

  Scenario: a catalog's secret key comes from Vault, the value is never shown, and the key can be read
    The run's domain owns the catalog, since only an owned catalog may use references. The access
    key stays a placeholder: nothing here uses the catalog's storage.

    # Step 1: a Vault config in the run's domain.
    Given path 'api/v1/bundles'
    And params { scope: 'OWNED', domain: '#(domain)' }
    When method get
    Then status 200
    * def bundle = response.items[0]
    * match bundle == '#notnull'
    * def bundleId = bundle.bundleId

    Given path configsPath
    And request { name: '#(configName)', bundleId: '#(bundleId)', host: '#(vaultAddr)', path: '#(vaultPath)', authMethod: 'TOKEN', authCredentials: { token: '#(vaultToken)' } }
    When method post
    Then status 201
    * def configId = response.id

    # Step 2: a catalog the domain owns. Only an owned catalog may use references.
    Given path catalogsPath
    When method get
    Then status 200
    * def builtIn = response.items.find(c => c.name == 'spark_catalog')
    * match builtIn == '#notnull'
    * def lakehouseDir = builtIn.lakehouseDir.replace(/\/+$/, '') + '/' + catalogName

    Given path catalogsPath
    And request
      """
      {
        name: '#(catalogName)',
        description: 'managed by iomete/tests/catalog/catalog-vault-secret.feature',
        lakehouseDir: '#(lakehouseDir)',
        catalogType: { type: 'iceberg', subtype: 'rest', classification: 'internal' }
      }
      """
    When method post
    Then status 200

    Given path catalogsPath, 'permissions', 'bulk'
    And request [ { catalogName: '#(catalogName)', domains: ['#(domain)'] } ]
    When method post
    Then status 200

    Given path catalogsPath, catalogName, 'owner'
    And request { domainId: '#(domain)' }
    When method put
    Then status 200

    # Step 3: point the secret key at the Vault key. The save reads it once, so a bad key would fail here.
    * def secretKeyRef = { key: '#(vaultKey)', source: { type: 'VAULT', id: '#(configId)' } }
    Given path catalogsPath, catalogName
    When method get
    Then status 200
    * def update = response
    * set update.credentials = { accessKey: 'karate-placeholder-access-key', secretKey: '', secretKeyRef: '#(secretKeyRef)' }
    Given path catalogsPath, catalogName
    And request update
    When method put
    Then status 200

    # Step 4: reading it back returns the reference, never a value.
    Given path domainCatalogsPath, catalogName
    When method get
    Then status 200
    And match response.credentials.secretKey == '********'
    And match response.credentials.secretKeyRef contains { key: '#(vaultKey)', source: { type: 'VAULT', id: '#(configId)' } }

    # Step 5: the status check reads the key from Vault, as a compute would.
    Given path domainCatalogsPath, catalogName, 'secret-status'
    When method get
    Then status 200
    And match response.readable == true
