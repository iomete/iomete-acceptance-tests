@lock=spark
Feature: Event Stream — events reach a Paimon table

  Computes open the `iomete` catalog as Iceberg, so this brings one that opens it as Paimon, as
  the stream does, to create the table and read it back. It skips unless IOMETE_PAIMON=true.
  The compute reaches S3 with a role, so it does not fit a catalog with access keys. A cancelled
  run leaves its database, iomete.karate_es_{runId}_*, since cleanup has no compute to drop it.

  Background:
    * if (!eventStreamEnabled) { karate.log('event streams are turned off on this install (eventStream flag), skipping'); karate.abort() }
    * if (!paimonEnabled) { karate.log('IOMETE_PAIMON is not true, skipping'); karate.abort() }
    # the compute has to reach the stream's own catalog and storage, which are on the local plane
    * if (dataPlaneStrategy != 'local') { karate.log('computes may be placed on another data plane, skipping'); karate.abort() }
    # external streams need the local plane — self-skip where there is none (see has-local-plane.feature)
    * def planes = karate.callSingle('classpath:iomete/helpers/dataplane/has-local-plane.feature')
    * if (!planes.hasLocalPlane) karate.log('external event streams need a local (default) data plane and this target has none — skipping')
    * if (!planes.hasLocalPlane) karate.abort()
    * def paimon = karate.callSingle('classpath:iomete/tests/event-stream/setup/paimon-catalog.feature', { domain: domain })
    * if (!paimon.available) karate.fail('IOMETE_PAIMON is true, but domain ' + domain + ' has no catalog named iomete')

    * def stream = karate.callSingle('classpath:iomete/tests/event-stream/setup/event-stream.feature', { domain: domain })

  Scenario: a batch of 1000 events arrives in a Paimon table whole, with nested values unchanged
    # per attempt, since a deleted compute's name can stay taken; the run id comes last
    * def suffix = java.lang.Long.toString(java.lang.System.currentTimeMillis(), 36)
    * def computeName = 'karate-paimon-' + suffix + '-' + runId
    * def database = 'iomete.karate_es_' + runId + '_' + suffix
    * def table = database + '.events'

    # The catalog's address and region, as the platform gives them to any compute.
    * def shared = karate.callSingle('classpath:iomete/tests/sql/setup/sql-compute.feature', { domain: domain })
    * def setting = function(name){ return karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { domain: domain, computeName: shared.computeName, statement: 'SET spark.sql.catalog.iomete.' + name }).result.values[1] }
    # Catalog updates would put Iceberg back every 10s. With its check on, Paimon fails without its
    # SQL extension, which plain reads and writes do not need.
    * def sparkConf =
      """
      {
        'spark.iomete.catalogUpdates.enabled': 'false',
        'spark.sql.catalog.iomete': 'org.apache.paimon.spark.SparkCatalog',
        'spark.sql.catalog.iomete.metastore': 'rest',
        'spark.sql.catalog.iomete.uri': '#(setting("uri") + "/paimon")',
        'spark.sql.catalog.iomete.warehouse': 'iomete',
        'spark.sql.catalog.iomete.token.provider': 'bear',
        'spark.sql.catalog.iomete.token': 'unused',
        'spark.sql.catalog.iomete.s3.endpoint.region': '#(setting("client.region"))',
        'spark.sql.catalog.iomete.s3.aws.credentials.provider': 'software.amazon.awssdk.auth.credentials.WebIdentityTokenFileCredentialsProvider',
        'spark.paimon.requiredSparkConfsCheck.enabled': 'false'
      }
      """
    # over Spark Connect, since a query from the SQL editor loads the platform's catalogs first
    * def SparkConnectClient = Java.type('iomete.helpers.connection.SparkConnectClient')
    * def connectUrl = null
    * def runQuery = function(statement){ return SparkConnectClient.query(connectUrl, token, statement, karate.get('sparkConnectCert')) }
    * configure afterScenario =
      """
      function() {
        try {
          if (connectUrl) {
            runQuery('DROP TABLE IF EXISTS ' + table);
            runQuery('DROP DATABASE IF EXISTS ' + database);
          }
        } finally {
          karate.call('classpath:iomete/helpers/compute/delete-compute.feature', { name: computeName });
        }
      }
      """
    # the stream's own Spark image, since sparkImage may have no Paimon
    * def image = karate.call('classpath:iomete/helpers/event-stream/get-stream.feature', { streamId: stream.streamId }).stream.image.sink
    * karate.log('the stream runs Spark image ' + image)
    * def created = karate.call('classpath:iomete/helpers/compute/create-compute.feature', { name: computeName, image: image, sparkConf: sparkConf, singleNode: true })
    * def connectUrl = karate.call('classpath:iomete/helpers/connection/spark-connect-url.feature', { computeId: created.computeId }).connectUrl

    # IF NOT EXISTS, since the client retries a statement whose answer it did not get
    * runQuery('CREATE DATABASE IF NOT EXISTS ' + database)
    * runQuery('CREATE TABLE IF NOT EXISTS ' + table + ' (seq int, label string, ts timestamp, addr struct<city: string>, tags array<string>) USING paimon')

    * def label = 'paimon-' + runId
    * def build =
      """
      function() {
        var out = [];
        for (var i = 0; i < 1000; i++) out.push({ seq: i, label: label, ts: '2024-01-15T10:30:00Z', addr: { city: 'Baku' }, tags: ['alpha', 'beta'] });
        return out;
      }
      """
    * def sent = karate.call('classpath:iomete/helpers/event-stream/ingest.feature', { ingestPath: stream.ingestPath, table: table, events: build() })
    * if (sent.code != 200) karate.fail('ingest answered ' + sent.code + ': ' + sent.body)

    * def waitForRows =
      """
      function() {
        var count = 0;
        for (var i = 0; i < 20; i++) {
          java.lang.Thread.sleep(15000);
          count = runQuery('SELECT count(*) AS n FROM ' + table)[0].n;
          if (count >= 1000) return;
        }
        karate.fail(count + ' of 1000 rows arrived within 5 minutes');
      }
      """
    * waitForRows()

    # Both counts: a file loaded twice would pass the distinct one alone.
    * def totals = runQuery('SELECT count(*) AS total, count(DISTINCT seq) AS seqs FROM ' + table)
    * match totals == [{ total: 1000, seqs: 1000 }]
    * def row = runQuery('SELECT label, unix_seconds(ts) AS ts, addr.city AS city, tags[1] AS tag FROM ' + table + ' WHERE seq = 999')
    * match row == [{ label: '#(label)', ts: 1705314600, city: 'Baku', tag: 'beta' }]
