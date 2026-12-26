Feature: Delete the domain this run created, and say what stays behind.

  The last teardown step: run it after cleanup-run, which needs the run's SQL compute to drop
  its databases. Deleting the domain removes everything still running in it. Shared objects
  outside the domain stay, and are listed as a warning.

  Run it with `make cleanup-run-domain`. Targeted by path and never scanned, since helpers/
  sits outside iomete/tests.

  Scenario: delete the run's domain
    * def warn = function(line){ java.lang.System.out.println('WARNING: ' + line) }
    * def kept = ['the karate-* node types, which the next run reuses']
    * if (dataAccessAuditEnabled) kept.push('the data access audit table, spark_catalog.iomete_system_db.data_access_audit')

    * if (!domainOwnedByRun && !platformAtLeast('4.0.2')) kept.push('domain ' + domain + ': this platform cannot delete domains before 4.0.2')
    * if (!domainOwnedByRun && platformAtLeast('4.0.2')) kept.push('domain ' + domain + (domainGiven ? ': set by IOMETE_DOMAIN, so the suite does not own it' : ': built in, used because private domains are on'))
    # nothing can be deleted before 4.0.2; from there the extra domains below are swept even where the run does not own its domain
    * if (!platformAtLeast('4.0.2')) karate.forEach(kept, warn)
    * if (!platformAtLeast('4.0.2')) karate.abort()

    * def removed = []
    * def failed = []
    * def deleteDomain = function(id){ var r = karate.call('classpath:iomete/helpers/domain/delete-domain.feature', { domain: id }); r.removed.forEach(x => removed.push(x)); r.failed.forEach(x => failed.push(x)) }
    * if (domainOwnedByRun) deleteDomain(domain)

    # the extra domains a scenario makes (karate-rv-<run id>-*, karate-ns-<run id>-*, karate-mcpp-<run id>-*, karate-am-<run id>-*), which a cancelled run never deleted
    Given url baseUrl
    And path 'api/v1/admin/domains'
    When method get
    Then status 200
    * def listed = response
    * def extra = listed.filter(d => d.id.startsWith('karate-rv-' + runId + '-') || d.id.startsWith('karate-ns-' + runId + '-') || d.id.startsWith('karate-mcpp-' + runId + '-') || d.id.startsWith('karate-am-' + runId + '-'))
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * def removeAt = function(label, path) { var r = karate.http(baseUrl + '/' + path).headers(adminHeaders).delete(); if (r.status < 300) removed.push(label); else if (r.status != 404) failed.push(label + ': ' + r.status) }
    # the secrets admin-managed-domain-admin-access saves as its two admins outlive a domain, so
    # they go first, while the domain still answers
    * def amSecrets = function(d) { if (d.id.startsWith('karate-am-')) ['karate-super-admin', 'karate-domain-manager'].forEach(k => removeAt('secret ' + k + ' of ' + d.id, 'api/v2/domains/' + d.id + '/secrets/' + k)) }
    * karate.forEach(extra, d => { amSecrets(d); deleteDomain(d.id) })
    # the catalogs scenarios make (karate_am_<run id>_*, karate_mcp_cat_<run id>_*, karate_shared_<run id>_*), which every admin sees until they are gone
    * def catalogs = karate.http(baseUrl + '/api/v1/admin/spark/settings/catalogs').headers(adminHeaders).get()
    * def runCatalogs = catalogs.status == 200 ? catalogs.body.items.filter(c => ['karate_am_', 'karate_mcp_cat_', 'karate_shared_'].some(p => c.name.startsWith(p + runId + '_'))) : []
    * if (catalogs.status != 200) failed.push('catalogs: listing answered ' + catalogs.status)
    * karate.forEach(runCatalogs, c => removeAt('catalog ' + c.name, 'api/v1/admin/spark/settings/catalogs/' + c.name))
    # the access policies on the karate_shared_* ones (karate-shared-<run id>-*), made from 4.2.0 on. Not
    # listed before that, so a token without the data security role still cleans up an older platform
    * def policiesPath = 'api/v1/admin/data-security/access/policy'
    * def policies = platformAtLeast('4.2.0') ? karate.http(baseUrl + '/' + policiesPath).headers(adminHeaders).get() : { status: 200, body: [] }
    * def runPolicies = policies.status == 200 ? policies.body.filter(p => p.name.startsWith('karate-shared-' + runId + '-')) : []
    * if (policies.status != 200) failed.push('access policies: listing answered ' + policies.status)
    * karate.forEach(runPolicies, p => removeAt('access policy ' + p.name, policiesPath + '/' + p.id))
    * url baseUrl

    # the private domains a scenario makes (karate-priv-<run id>-*): no admin can list or delete
    # their catalogs, so these go through their owner
    * def deletePrivateDomain = function(id){ var r = karate.call('classpath:iomete/helpers/domain/delete-private-domain.feature', { domain: id }); r.removed.forEach(x => removed.push(x)); r.failed.forEach(x => failed.push(x)) }
    * def leftPrivate = listed.filter(d => d.id.startsWith('karate-priv-' + runId + '-'))
    * karate.forEach(leftPrivate, d => deletePrivateDomain(d.id))

    # the users and groups scenarios put in those domains (karate-priv-<role>-<run id>-<suffix>,
    # karate-am-<role>-<run id>-<suffix>), found by name, since a cancelled scenario can leave them
    # without their domain. The search matches anywhere in the name, so the prefix is checked here
    * def isRunMember = function(n) { return ['priv', 'am'].some(p => ['owner', 'member', 'idp', 'plain', 'group'].some(r => { var s = 'karate-' + p + '-' + r + '-' + runId; return n == s || n.startsWith(s + '-') })) }
    * def sweepByName = function(kind, path, nameOf) { var r = karate.http(baseUrl + '/' + path + '?searchText=' + runId + '&page=0&size=500').headers(adminHeaders).get(); if (r.status != 200) { failed.push(kind + 's: listing answered ' + r.status); return; } r.body.items.map(nameOf).filter(isRunMember).forEach(n => removeAt(kind + ' ' + n, path + '/' + n)) }
    * sweepByName('user', 'api/v1/admin/identity/users', u => u.username)
    * sweepByName('group', 'api/v1/admin/identity/groups', g => g.name)
    * url baseUrl

    # straight to stdout: `print` only reaches the HTML report
    * eval java.lang.System.out.println('run ' + runId + ': removed ' + removed.length + ' item(s)' + (removed.length ? ': ' + removed.join(', ') : ''))
    * karate.forEach(kept, warn)
    * match failed == []
