@ignore
Feature: Iceberg rows the Doris features read, seeded once per run via karate.callSingle.
  Doris reads only Iceberg REST catalogs, never spark_catalog, so the rows go into the run's
  maintenance catalog, written by the shared Spark SQL compute from the same fixture file the Spark
  features seed from. Doris learns a catalog's tables through its catalog sync, about a minute
  apart, so the setup waits until the Doris compute reads the table. make cleanup-run drops it.
  Returns computeName (the Doris compute), userToken (the Doris user's), table and employees.

  Scenario: write the rows with Spark, then wait until Doris reads them
    * def maintenanceDb = karate.callSingle('classpath:iomete/tests/maintenance/setup/maintenance-db.feature', { domain: domain })
    * def doris = karate.callSingle('classpath:iomete/tests/sql/setup/doris-compute.feature', { domain: domain })
    * def computeName = doris.computeName
    * def userToken = karate.callSingle('classpath:iomete/tests/sql/setup/doris-user.feature', { domain: domain }).userToken
    * def table = maintenanceDb.catalogName + '.' + maintenanceDb.database + '.' + fixtures.dorisTable

    * def employees = read('classpath:iomete/tests/sql/setup/data/employees.json')
    * def employeeRows = employees.map(e => '(' + e.id + ", '" + e.name + "', " + e.salary + ')').join(', ')
    * def runSpark = function(statement) { karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { domain: domain, computeName: maintenanceDb.computeName, statement: statement }) }
    * runSpark('CREATE OR REPLACE TABLE ' + table + ' (id INT, name STRING, salary DOUBLE)')
    * runSpark('INSERT INTO ' + table + ' VALUES ' + employeeRows)

    * def waitUntilDorisReads =
      """
      function() {
        var deadline = java.lang.System.currentTimeMillis() + 5 * 60 * 1000;
        var last = null;
        while (java.lang.System.currentTimeMillis() < deadline) {
          var o = karate.call('classpath:iomete/helpers/query/run-doris-query.feature', { domain: domain, userToken: userToken, computeName: computeName, statement: 'SELECT COUNT(*) AS total FROM ' + table });
          if (o.submitStatus == 200 && o.resultStatus == 200 && o.status == 'COMPLETED') return true;
          last = o.submitStatus != 200 ? 'submit ' + o.submitStatus + ': ' + karate.toJson(o.submitBody) : 'result ' + o.resultStatus + ', ' + o.status;
          karate.log('Doris compute ' + computeName + ' cannot read ' + table + ' yet: ' + redact(last.substring(0, 300)));
          java.lang.Thread.sleep(10000);
        }
        return 'Doris compute ' + computeName + ' still cannot read ' + table + ' after 5 min. Doris syncs only Iceberg REST catalogs on S3 storage with a region. Last answer: ' + redact(String(last));
      }
      """
    * def readFailure = waitUntilDorisReads()
    * if (readFailure !== true) karate.fail(readFailure)
