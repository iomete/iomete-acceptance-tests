@ignore
Feature: Delete a private domain a scenario left behind, with its catalogs and test users (plumbing).
  For cleanup-run-domain: a cancelled run skips the scenario's own teardown. No admin can list or
  delete a private domain's catalogs, so this signs in as its owner, deletes them, then deletes the
  domain as the admin. The scenarios name their users karate-priv-owner-<run id>,
  karate-priv-member-<run id> and karate-priv-plain-<run id>, and their group
  karate-priv-group-<run id>, so the first user is the owner signed in as and all of them are
  removed. No admin may set a private domain owner's password, so the owner is deleted and created
  again to sign in with its new temporary password: ownership is kept by username. The scenarios
  create no runtimes in these domains but job definitions that never run and one compute. Those are
  deleted first, as the owner, since the platform refuses to release a namespace a private domain
  still uses.
  Then the domain's namespaces are released, before the domain: deleting a domain does not release
  its namespaces, and a namespace a private domain holds stays closed to every other domain. A
  domain whose namespaces could not be released is kept and reported as failed, so the next sweep
  tries again.
  Call it with:
    karate.call('classpath:iomete/helpers/domain/delete-private-domain.feature', { domain: 'karate-priv-...' })
  Returns:
    removed  what it deleted, one line per item
    failed   what it could not delete, one line per item

  Scenario: delete the domain's catalogs as its owner, then the domain and the users
    * def removed = []
    * def failed = []
    * def ownerUser = 'karate-priv-owner-' + runId
    * def memberUser = 'karate-priv-member-' + runId
    * def plainUser = 'karate-priv-plain-' + runId
    * def adminHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }

    # sign in as the owner with a new user's temporary password
    * karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: ownerUser })
    * def recreated = karate.call('classpath:iomete/helpers/user/create-user.feature', { username: ownerUser })
    * def login = call read('classpath:iomete/helpers/user/login.feature') { username: '#(ownerUser)', password: '#(recreated.temporaryPassword)' }
    * def ownerHeaders = { Authorization: '#("Bearer " + login.accessToken)' }

    # the domain's own catalogs; a fresh login's domains are cached for a few seconds
    * def catalogsPath = 'api/v1/domains/' + domain + '/spark/settings/catalogs'
    * configure headers = ownerHeaders
    * configure retry = { count: 15, interval: 2000 }
    Given url baseUrl
    And path catalogsPath
    And retry until responseStatus != 403
    When method get
    * def owned = responseStatus == 200 ? response.items.filter(c => c.ownerDomainId == domain) : []
    * if (responseStatus != 200) failed.push('catalogs of domain ' + domain + ': listing as the owner answered ' + responseStatus)
    * def deleteCatalog = function(c){ var r = karate.http(baseUrl + '/' + catalogsPath + '/' + c.name).headers(ownerHeaders).delete(); if (r.status == 200 || r.status == 204 || r.status == 404) removed.push('catalog ' + c.name); else failed.push('catalog ' + c.name + ': ' + r.status) }
    * karate.forEach(owned, deleteCatalog)

    # job definitions, as the owner: one still defined in a namespace keeps that namespace from being released
    * def jobsPath = 'api/v1/domains/' + domain + '/spark/jobs'
    Given url baseUrl
    And path jobsPath
    When method get
    * def jobs = responseStatus == 200 ? response : []
    * if (responseStatus != 200) failed.push('jobs of domain ' + domain + ': listing as the owner answered ' + responseStatus)
    * def deleteJob = function(j){ var r = karate.http(baseUrl + '/' + jobsPath + '/' + j.id).headers(ownerHeaders).delete(); if (r.status < 300 || r.status == 404) removed.push('job ' + j.name); else failed.push('job ' + j.name + ': ' + r.status) }
    * karate.forEach(jobs, deleteJob)

    # computes, as the owner (no admin may): a compute keeps its namespace and the domain from
    # being released, and goes only once its pods are gone, so wait up to 5 minutes for the list to empty
    * def computesPath = baseUrl + '/api/v2/domains/' + domain + '/compute'
    * def listComputes = function(){ var r = karate.http(computesPath).headers(ownerHeaders).get(); return r.status == 200 ? (r.body.items || r.body) : null }
    * def computes = listComputes()
    * if (computes == null) failed.push('computes of domain ' + domain + ': listing as the owner failed')
    * def computes = computes || []
    * def deleteCompute = function(c){ var r = karate.http(computesPath + '/' + c.id).headers(ownerHeaders).delete(); if (r.status < 300 || r.status == 404) { removed.push('compute ' + c.name); return true; } failed.push('compute ' + c.name + ': ' + r.status); return false }
    * def allDeleted = computes.map(deleteCompute).every(ok => ok)
    * def waitComputesGone = function(){ for (var i = 0; i < 60; i++) { var left = listComputes(); if (left != null && left.length == 0) return; java.lang.Thread.sleep(5000) } failed.push('computes of domain ' + domain + ': still listed 5 minutes after their delete') }
    * if (computes.length > 0 && allDeleted) waitComputesGone()

    # the namespaces the domain holds, listed as the owner and released as the admin
    Given url baseUrl
    And path 'api/v3/domains', domain, 'namespaces'
    When method get
    * def namespaces = responseStatus == 200 ? response : []
    * if (responseStatus != 200) failed.push('namespaces of domain ' + domain + ': listing as the owner answered ' + responseStatus)
    * def releaseNamespace = function(n){ var r = karate.http(baseUrl + '/api/v2/domains/' + domain + '/namespaces/' + n.namespace + '?dataPlane=' + (n.dataPlane || 'default')).headers(adminHeaders).delete(); if (r.status < 300 || r.status == 404) removed.push('namespace ' + n.namespace + ' of domain ' + domain); else failed.push('namespace ' + n.namespace + ' of domain ' + domain + ': ' + r.status) }
    * karate.forEach(namespaces, releaseNamespace)

    # the domain, as the admin, and only once its namespaces are released: a deleted private
    # domain keeps a namespace it still holds closed to every domain, and no sweep finds it again
    * def holdsNamespace = failed.filter(f => f.startsWith('namespace')).length > 0
    * if (holdsNamespace) failed.push('domain ' + domain + ': kept, since it still holds a namespace')
    * configure headers = adminHeaders
    * def deleted = holdsNamespace ? { status: 0 } : karate.http(baseUrl + '/api/v1/admin/domains/' + domain).headers(adminHeaders).delete()
    * if (deleted.status == 204) removed.push('domain ' + domain)
    * if (!holdsNamespace && deleted.status != 204 && deleted.status != 400 && deleted.status != 404) failed.push('domain ' + domain + ': ' + deleted.status + ' ' + karate.toString(deleted.body))

    * karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: ownerUser })
    * karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: memberUser })
    * karate.call('classpath:iomete/helpers/user/delete-user.feature', { username: plainUser })
    * removed.push('users ' + ownerUser + ', ' + memberUser + ', ' + plainUser)
    # the group private-domain-admin-denials adds as a member
    * def group = karate.http(baseUrl + '/api/v1/admin/identity/groups/karate-priv-group-' + runId).headers(adminHeaders).delete()
    * if (group.status < 300) removed.push('group karate-priv-group-' + runId)
    * if (group.status >= 300 && group.status != 404) failed.push('group karate-priv-group-' + runId + ': ' + group.status)
    * url baseUrl
