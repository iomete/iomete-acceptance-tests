@ignore
Feature: Create the platform event log table on a given compute, if it is missing (helper).
  Usage: karate.call('classpath:iomete/helpers/audit/create-platform-event-logs-table.feature', { domain: domain, computeName: name, computeDataPlane: plane })

  The docs (iom-docs user-guide/system-tables.md) ask an admin to run the table's statement once;
  nothing creates it, and the services that send events to it lose them until it exists. The
  columns, types and partitioning are the docs', without the column comments. The table is shared
  and never dropped, like the data access audit table.

  Scenario: create the table if it is missing
    * def queryFeature = queryFeatureFor(computeDataPlane)
    * def run = function(statement){ karate.call(queryFeature, { domain: domain, computeName: computeName, statement: statement }) }
    * run('CREATE DATABASE IF NOT EXISTS spark_catalog.iomete_system_db')
    * text ddl =
      """
      CREATE TABLE IF NOT EXISTS spark_catalog.iomete_system_db.platform_event_logs (
        __id__ STRING NOT NULL, __ts__ TIMESTAMP NOT NULL, __write_id__ STRING NOT NULL,
        user_id STRING, occurred_at TIMESTAMP, service STRING, action STRING, success BOOLEAN,
        payload STRING, token_id STRING, token_masked STRING)
      USING iceberg
      PARTITIONED BY (days(__ts__), __write_id__)
      """
    * run(ddl)
