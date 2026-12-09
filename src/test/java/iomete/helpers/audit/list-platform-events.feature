@ignore
Feature: List a service's rows of platform_event_logs for some names or request ids (helper).
  Usage: def r = karate.call('classpath:iomete/helpers/audit/list-platform-events.feature',
                             { computeName: c, names: ['karate-conn-x'] })
  or, to find the rows of given requests whatever they name (a read has no name to filter on),
  pass `ids: [<x-iomete-request-id>, ...]` instead of `names`. `actionPrefix` picks the rows' kind:
  the default `model_gateway:` is the admin changes, `model_gateway_chat:` the chats (a chat row's
  `__id__` is the request's `x-iomete-request-id`). `service` picks whose rows: the default
  `iom-ai-services` is the Model Gateway's, `iom-mcp-server` the MCP server's (action `tool:<name>`).
  and read r.rows: one object per event, oldest first, with id, userId, action, success, payload
  (the stored JSON text), name, decision (chat rows), status and code.

  It is the first-row-per-__id__ query the gateway's SPEC gives readers: the sink can send a batch
  again after a lost answer, so a row can land twice. Rows are filtered on the payload's `name`,
  which the run's own objects carry (their names hold the run id), since every run on the target
  writes into the same table. The name filter sits inside the dedup and the read is bounded to the
  last day (the table is partitioned by day), so a table that grows for months stays cheap to poll.
  A refused write names its target there as well.

  Scenario: read the rows
    * def quoted = function(list) { return list.map(n => "'" + n.replace(/'/g, "''") + "'").join(', ') }
    * def actionPrefix = karate.get('actionPrefix') || 'model_gateway:'
    * def service = karate.get('service') || 'iom-ai-services'
    * def byIds = karate.get('ids') != null
    * def matchRows = byIds ? '__id__ IN (' + quoted(ids) + ')' : "get_json_object(payload, '$.name') IN (" + quoted(names) + ')'
    * text statement =
      """
      SELECT to_json(named_struct(
               'id', __id__, 'userId', user_id, 'action', action, 'success', success,
               'payload', payload, 'name', get_json_object(payload, '$.name'),
               'decision', get_json_object(payload, '$.decision'),
               'status', get_json_object(payload, '$.status'), 'code', get_json_object(payload, '$.code')))
      FROM (
        SELECT *, row_number() OVER (PARTITION BY __id__ ORDER BY __ts__) AS rn
        FROM spark_catalog.iomete_system_db.platform_event_logs
        WHERE service = '<service>' AND action LIKE '<prefix>%'
          AND __ts__ >= current_timestamp() - INTERVAL 1 DAY
          AND <match>
      )
      WHERE rn = 1
      ORDER BY occurred_at
      """
    * def statement = statement.replace('<service>', service).replace('<prefix>', actionPrefix).replace('<match>', matchRows)
    # the compute answers from its cached copy of the table, which the event stream writes behind its back
    * karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { computeName: computeName, statement: 'REFRESH TABLE spark_catalog.iomete_system_db.platform_event_logs' })
    * def outcome = karate.call('classpath:iomete/helpers/query/run-query-v2.feature', { computeName: computeName, statement: statement })
    # one JSON text per row; a single column comes back flat. A result with no rows has no `values`
    # key at all (and `result.values` would then be the map's own method), so go by dataCount
    * def texts = outcome.result.dataCount > 0 ? outcome.result.values : []
    * def rows = texts.map(v => karate.fromString(v))
