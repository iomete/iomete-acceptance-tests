@lock=sql
Feature: Spark Connect, a compute answers over the Spark Connect connection string it advertises

  Everything else in the suite queries through the SQL editor API. This connects the way a
  PySpark or Scala client does: the compute's Spark Connect endpoint, filled in the way the
  console fills it (helpers/connection/spark-connect-url.feature), through the public gateway.

  Background:
    # only runs queries, so it borrows the run's shared SQL compute rather than starting one
    * def sqlCompute = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })

    * def connectUrl = karate.call('classpath:iomete/helpers/connection/spark-connect-url.feature', { computeId: sqlCompute.result.computeId }).connectUrl
    * def SparkConnectClient = Java.type('iomete.helpers.connection.SparkConnectClient')
    # Optional custom SSL certificate for self-signed or custom CA certificates (IOMETE_SPARK_CONNECT_CERT)
    * def certPath = karate.get('sparkConnectCert')

  Scenario: the Spark Connect connection string runs a query and rejects a bad token
    * def rows = SparkConnectClient.query(connectUrl, token, "SELECT id, CONCAT('row-', id) AS label FROM VALUES (1), (2), (3) AS t(id) ORDER BY id", certPath)
    * match rows == [{ id: 1, label: 'row-1' }, { id: 2, label: 'row-2' }, { id: 3, label: 'row-3' }]

    # the gRPC status is what tells an authentication failure apart from any other
    * def rejected = SparkConnectClient.failure(connectUrl, 'karate-not-a-token', 'SELECT 1', certPath)
    * if (rejected == null || !/UNAUTHENTICATED|PERMISSION_DENIED/.test(rejected)) karate.fail('bad token was not rejected as unauthenticated: ' + rejected)
