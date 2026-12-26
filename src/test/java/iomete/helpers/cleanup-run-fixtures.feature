Feature: Delete the fixtures this run owns, the suite's data teardown.

  Scoped deliberately to the fixtures listed in karate-config.js: the ones built once per run
  via callSingle and shared across features, so no single scenario knows when it is safe to
  drop them. Everything else a scenario creates, it deletes itself; that is the convention and
  this is not a substitute for it. A scenario that fails before its own cleanup still leaks
  until the run's domain is deleted, or for good, so prefer an afterScenario. The two exceptions
  are platform-wide objects a cancelled run's afterScenario never removed, matched by the run id:
  the OIDC integration and the Model Gateway connections and provider keys.

  Databases need a compute to drop. CI no longer stops the computes, so one is normally still
  up; when there is none this skips them rather than paying a cold start on every run.

  Run it with `make cleanup-run`. Targeted by path and never scanned, since helpers/ sits
  outside iomete/tests.

  Scenario: delete this run's fixtures
    * def removed = []
    * def failed = []

    # --- the security user ---------------------------------------------------------------
    # deleting a user leaves its grant rows behind, so revoke them while the compute still exists
    * karate.call('classpath:iomete/helpers/user/revoke-bundle-grants.feature', { username: fixtures.securityUser, computeName: fixtures.securityCompute })
    Given url baseUrl
    And path 'api/v1/admin/identity/users', fixtures.securityUser
    When method delete
    Then assert responseStatus == 404 || (responseStatus >= 200 && responseStatus < 300)
    * if (responseStatus != 404) removed.push(fixtures.securityUser)
    # its allow policy on the security database; a no-op when absent, so it is not counted among the removed
    * karate.call('classpath:iomete/helpers/security/delete-policy.feature', { kind: 'access', name: fixtures.securityPolicy })

    # --- one user per admin role (helpers/user/admin-personas.feature) ------------------------
    * def tokenHeaders = { 'X-API-Token': '#(token)', Authorization: '#("Bearer " + token)' }
    * def deletePersona = function(username) { var r = karate.http(baseUrl + '/api/v1/admin/identity/users/' + username).headers(tokenHeaders).delete(); if (r.status < 300) removed.push(username); else if (r.status != 404) failed.push(username + ': ' + r.status) }
    * karate.forEach(Object.keys(fixtures.adminPersonas).map(k => fixtures.adminPersonas[k]), deletePersona)
    * url baseUrl

    # --- the Doris user: its grant on the domain's bundle first, which deleting a user leaves behind ---
    * def dropDorisUser =
      """
      function() {
        if (!dorisComputesEnabled) return;
        var bundles = karate.http(baseUrl + '/api/v1/bundles?scope=OWNED&domain=' + domain).headers(tokenHeaders).get();
        if (bundles.status == 200 && bundles.body.items && bundles.body.items.length) {
          try {
            karate.call('classpath:iomete/helpers/user/revoke-bundle-grant.feature', { bundleId: bundles.body.items[0].bundleId, username: fixtures.dorisUser });
          } catch (e) {
            failed.push(fixtures.dorisUser + ' grant: ' + e);
          }
        }
        var r = karate.http(baseUrl + '/api/v1/admin/identity/users/' + fixtures.dorisUser).headers(tokenHeaders).delete();
        if (r.status < 300) removed.push(fixtures.dorisUser); else if (r.status != 404) failed.push(fixtures.dorisUser + ': ' + r.status);
      }
      """
    * dropDorisUser()
    * url baseUrl

    # --- the Doris features' table, while its catalog is still there ------------------------
    # PURGE, or its files stay in the bucket; like the databases below, it needs this run's SQL compute up
    * def dropDorisTable =
      """
      function() {
        if (!dorisComputesEnabled) return;
        var listing = karate.http(baseUrl + '/api/v2/domains/' + domain + '/compute').headers(tokenHeaders).get();
        var items = listing.status == 200 ? (listing.body.items || []) : [];
        if (!items.find(c => c.driverStatus == 'ACTIVE' && c.name == fixtures.sqlCompute)) return;
        // a run that never made the maintenance catalog has no table to drop
        var catalogs = karate.http(baseUrl + '/api/v1/admin/spark/settings/catalogs').headers(tokenHeaders).get();
        if (catalogs.status != 200 || !(catalogs.body.items || []).find(c => c.name == fixtures.maintenanceCatalog)) return;
        var table = fixtures.maintenanceCatalog + '.karate_maintenance_db.' + fixtures.dorisTable;
        try {
          karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { domain: domain, computeName: fixtures.sqlCompute, statement: 'DROP TABLE IF EXISTS ' + table + ' PURGE' });
        } catch (e) {
          failed.push(table + ': ' + e);
        }
      }
      """
    * dropDorisTable()
    * url baseUrl

    # --- the maintenance catalog ---------------------------------------------------------
    Given url baseUrl
    And path 'api/v1/admin/spark/settings/catalogs', fixtures.maintenanceCatalog
    When method delete
    Then assert responseStatus == 404 || (responseStatus >= 200 && responseStatus < 300)
    * if (responseStatus != 404) removed.push(fixtures.maintenanceCatalog)

    # --- the catalog-sync job of the catalog features ------------------------------------------
    # a no-op when absent, so it is not counted among the removed; reported rather than failed
    # on, so a jobs outage cannot stop the databases and computes below from being dropped
    * def deleteSyncJob =
      """
      function() {
        try { karate.call('classpath:iomete/helpers/job/delete-job.feature', { name: fixtures.catalogSyncJob }); }
        catch (e) { failed.push(fixtures.catalogSyncJob + ': ' + e); }
      }
      """
    * deleteSyncJob()

    # --- the maintenance catalog's access policy -------------------------------------------
    # a no-op when absent, so it is not counted among the removed
    * karate.call('classpath:iomete/helpers/security/delete-policy.feature', { kind: 'access', name: fixtures.maintenancePolicy })

    # --- the run domain's grant on the catalog of Paimon tables ------------------------------
    # 404 when there is none; deleting the domain would leave it
    * def revokeGrant = function() { var r = karate.http(baseUrl + '/api/v1/admin/spark/settings/catalogs/iomete/permissions/' + domain).headers(tokenHeaders).delete(); if (r.status >= 300 && r.status != 404) failed.push('grant on catalog iomete: ' + r.status) }
    * if (domainOwnedByRun) revokeGrant()
    * url baseUrl

    # --- the OIDC integration, if a cancelled run left it -------------------------------------
    # oidc-manual-endpoints deletes it itself; this only catches the afterScenario a cancel skipped.
    # The helper never touches an integration with another client. Reported rather than failed on
    * def deleteOidc =
      """
      function() {
        try {
          if (karate.call('classpath:iomete/helpers/settings/delete-oidc-integration.feature').removed) removed.push('OIDC integration ' + fixtures.oidcClient);
        } catch (e) { failed.push('OIDC integration ' + fixtures.oidcClient + ': ' + e); }
      }
      """
    * deleteOidc()

    # --- Model Gateway connections and provider keys, if a cancelled run left them ---------------
    # each gateway feature deletes its own; this only catches the afterScenario a cancel skipped.
    # Only names carrying this run's id, connections before keys. Reported rather than failed on
    * def deleteGatewayObjects =
      """
      function() {
        try {
          var r = karate.call('classpath:iomete/helpers/ai/delete-run-gateway-objects.feature');
          for (var i = 0; i < r.removed.length; i++) removed.push(r.removed[i]);
          for (var j = 0; j < r.failed.length; j++) failed.push(r.failed[j]);
        } catch (e) { failed.push('Model Gateway objects: ' + e); }
      }
      """
    * deleteGatewayObjects()

    # --- the databases, if this run's compute is up ---------------------------------------
    # named exactly rather than taking the first ACTIVE one: that would also match a compute
    # a scenario created and the pre-V2 compat compute, which cannot serve the V2 queries below
    Given url baseUrl
    And path 'api/v2/domains/' + domain + '/compute'
    When method get
    Then assert responseStatus == 200 || responseStatus == 404
    * def computes = responseStatus == 200 ? (response.items || response) : []
    * def liveCompute = computes.find(c => c.driverStatus == 'ACTIVE' && c.name == fixtures.sqlCompute)

    * def dropDatabases =
      """
      function() {
        if (!liveCompute) {
          karate.log('no ACTIVE compute, leaving the databases of this run behind; start a compute and run cleanup again to drop them');
          return;
        }
        var run = function(statement) {
          return karate.call('classpath:iomete/helpers/query/run-query-v2.feature',
                             { domain: domain, computeName: liveCompute.name, statement: statement }).result;
        };
        // built here, not as a step-level array literal: bare vars do not resolve in those
        var databases = [fixtures.db, fixtures.ddlDb, fixtures.dmlDb, fixtures.securityDb, fixtures.eventStreamDb, fixtures.catalogDb];
        // A run only creates the databases its features asked for, and SHOW TABLES throws on
        // one that does not exist, so ask what is actually there rather than per-database
        // try/catch, which would report every absent one as a failure.
        var existing = (run('SHOW DATABASES IN spark_catalog') || {}).values || [];
        for (var i = 0; i < databases.length; i++) {
          var db = databases[i];
          var bare = db.substring(db.lastIndexOf('.') + 1);
          if (existing.indexOf(bare) < 0) continue;
          try {
            // The crawler's registered copy, if a cancelled run left it: it shares its source's
            // files, so it goes first and without PURGE.
            run('DROP TABLE IF EXISTS ' + db + '.karate_crawler_registered_' + runId);
            // Views a cancelled run left, before the tables: SHOW TABLES lists them too, and
            // DROP TABLE refuses a view. SHOW VIEWS flattens like SHOW TABLES, and also lists
            // the session's temporary views, which belong to no database.
            var views = (run('SHOW VIEWS IN ' + db) || {}).values || [];
            for (var v = 1; v < views.length; v += 3) if (String(views[v + 1]) == 'false') run('DROP VIEW IF EXISTS ' + db + '.' + views[v]);
            // CASCADE leaves member rows behind on this catalog, so drop the tables first.
            // SHOW TABLES flattens to [namespace, tableName, isTemporary, ...].
            var rows = (run('SHOW TABLES IN ' + db) || {}).values || [];
            for (var t = 1; t < rows.length; t += 3) run('DROP TABLE IF EXISTS ' + db + '.' + rows[t] + ' PURGE');
            run('DROP DATABASE IF EXISTS ' + db);
            removed.push(db);
          } catch (e) {
            failed.push(db + ': ' + e);
          }
        }
      }
      """
    * dropDatabases()
    # the admin's allow policy on this run's databases, only once they are dropped: on a fresh
    # install it is what lets the admin drop them. A no-op when absent.
    * karate.call('classpath:iomete/helpers/security/delete-policy.feature', { kind: 'access', name: fixtures.runDatabasesPolicy })

    # --- this run's computes, AFTER the databases they were needed to drop -----------------
    * def dropComputes =
      """
      function() {
        var names = [fixtures.sqlCompute, fixtures.securityCompute];
        for (var i = 0; i < names.length; i++) {
          // a run that never touched SQL or security features has nothing here
          if (!computes.find(c => c.name == names[i])) continue;
          try {
            karate.call('classpath:iomete/helpers/compute/delete-compute.feature', { name: names[i] });
            removed.push(names[i]);
          } catch (e) {
            failed.push(names[i] + ': ' + e);
          }
        }
      }
      """
    * dropComputes()
    # the Doris compute is not in the Spark listing above; the helper does nothing when it is absent
    * def dropDorisCompute = function() { try { karate.call('classpath:iomete/helpers/compute/delete-compute.feature', { name: fixtures.dorisCompute, engine: 'DORIS' }) } catch (e) { failed.push(fixtures.dorisCompute + ': ' + e) } }
    * if (dorisComputesEnabled) dropDorisCompute()

    * eval java.lang.System.out.println('cleanup for run ' + runId + ': removed ' + removed.length + ' fixture(s)' + (removed.length ? ' [' + removed.join(', ') + ']' : ''))
    * eval if (failed.length) java.lang.System.out.println('cleanup could not remove: ' + failed.join('; '))

    # Teardown must not turn a green run red, so a fixture that would not delete is reported
    # and left behind rather than failed on.
    * match removed == '#present'
