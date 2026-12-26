// Runs one statement through the V2 SQL API with the given headers and returns how it ended:
//   { completed, error, columns, values }
// error is null only when it completed; it holds the platform's own message, whether the statement
// was refused at submit or the query failed later. values are flattened row by row.
// args: baseUrl, domain, computeName, headers, statement, and optionally
//   retryWhile(outcome)  submit it again while this is true of a failed outcome, for a compute that
//                        cannot run queries yet or has not learned of a new catalog or policy
// Everything together gets 5 minutes. Set `url baseUrl` back before the scenario's next `path` step.
function(args) {
  var path = args.baseUrl + '/api/v2/domains/' + args.domain + '/sql/queries';
  var now = function() { return java.lang.System.currentTimeMillis(); };
  var deadline = now() + 5 * 60 * 1000;
  var ended = function(error) { return { completed: false, error: error, columns: null, values: null }; };
  var messageOf = function(res) { return (res.body && res.body.errorMessage) || karate.toString(res.body); };

  var runOnce = function() {
    var submitted = karate.http(path).headers(args.headers).post({ statement: args.statement, clusterName: args.computeName });
    if (submitted.status != 200) return ended('submit answered ' + submitted.status + ': ' + messageOf(submitted));
    var queryPath = path + '/' + submitted.body.queryId;
    var last = 'not read yet';
    while (now() < deadline) {
      var read = karate.http(queryPath).headers(args.headers).get();
      last = read.status == 200 ? read.body.status : 'HTTP ' + read.status;
      if (last == 'FAILED' || last == 'CANCELLED') return ended(last + ': ' + messageOf(read));
      if (last == 'COMPLETED') {
        var result = karate.http(queryPath + '/result').headers(args.headers).get();
        if (result.status != 200) return ended('completed, but its result answered ' + result.status + ': ' + messageOf(result));
        // a result with no rows has no values key
        var rows = result.body.dataCount > 0 ? result.body.values : [];
        return { completed: true, error: null, columns: (result.body.columns || []).map(function(c) { return c.field; }), values: rows };
      }
      java.lang.Thread.sleep(1000);
    }
    return ended('not finished after 5 minutes, last status ' + last);
  };

  var outcome = runOnce();
  while (!outcome.completed && args.retryWhile && args.retryWhile(outcome) && now() < deadline) {
    karate.log('retrying "' + args.statement + '": ' + karate.get('redact')(outcome.error).substring(0, 300));
    java.lang.Thread.sleep(3000);
    outcome = runOnce();
  }
  return outcome;
}
