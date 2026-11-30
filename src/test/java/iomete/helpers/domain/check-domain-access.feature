@ignore
Feature: Call a domain's endpoints as each admin and compare every answer with the expected one (helper).
  The one check the private-domain features share: every admin is refused in a private domain,
  and an admin-managed domain answers as it always did. It makes every call as every persona,
  collects each answer that differs from the expected one, and fails once, listing them all, so
  one run shows every gap instead of the first.
  Call it with:
    karate.call('classpath:iomete/helpers/domain/check-domain-access.feature',
                { domainId: 'karate-...', side: 'private', personas: personas, calls: calls })
  personas  [{ name, headers }], as admin-personas.feature returns them
  side      'private' or 'managed': which expectation of each call applies
  calls     [{ name, method, path, body, headers, private, managed }]
    path and body may hold {d} for the domain and {persona} for the persona's name in lower case
    private / managed: the expected answer by persona name, '*' for every other persona, as a
      status, a list of statuses, or { status, errorCode, message, messagePrefix, check }, where
      message may hold {d} too and check is a function of the response body and status. A side the call
      has no expectation for is not called.
  Returns:
    checked  how many answers were compared

  Scenario: call every endpoint as every persona
    * def fill = function(text, persona) { return text.split('{d}').join(domainId).split('{persona}').join(persona.toLowerCase().split('_').join('-')) }
    * def fillBody = function(body, persona) { return body == null ? null : JSON.parse(fill(JSON.stringify(body), persona)) }
    * def differences = []
    * def counter = { n: 0 }
    * def compare =
      """
      function(call, persona, expected, res) {
        var e = typeof expected == 'object' && !Array.isArray(expected) ? expected : { status: expected };
        var statuses = Array.isArray(e.status) ? e.status : [e.status];
        var body = res.body;
        var message = body && body.errorMessage != null ? body.errorMessage : (body ? body.detail : null);
        var problems = [];
        if (statuses.indexOf(res.status) < 0) problems.push('status ' + res.status + (message ? ' "' + message + '"' : '') + ', expected ' + statuses.join(' or '));
        if (e.errorCode && (!body || body.errorCode != e.errorCode)) problems.push('errorCode ' + (body ? body.errorCode : null) + ', expected ' + e.errorCode);
        if (e.message && message != fill(e.message, persona.name)) problems.push('message "' + message + '", expected "' + fill(e.message, persona.name) + '"');
        if (e.messagePrefix && (message == null || !message.startsWith(e.messagePrefix))) problems.push('message "' + message + '", expected it to start with "' + e.messagePrefix + '"');
        if (e.check && problems.length == 0 && !e.check(body, res.status)) problems.push('unexpected body ' + karate.toString(body));
        return problems;
      }
      """
    * def run =
      """
      function() {
        calls.forEach(function(call) {
          var expectations = call[side];
          if (!expectations) return;
          personas.forEach(function(persona) {
            var expected = expectations[persona.name] !== undefined ? expectations[persona.name] : expectations['*'];
            if (expected === undefined) return;
            var http = karate.http(baseUrl + '/' + fill(call.path, persona.name)).headers(karate.merge(persona.headers, call.headers || {}));
            var body = fillBody(call.body, persona.name);
            var res = body == null ? http.method(call.method.toUpperCase()) : http.method(call.method.toUpperCase(), body);
            counter.n++;
            var problems = compare(call, persona, expected, res);
            if (problems.length > 0) differences.push(call.name + ' as ' + persona.name + ' (' + call.method.toUpperCase() + ' ' + fill(call.path, persona.name) + '): ' + problems.join('; '));
          });
        });
      }
      """
    * run()
    # karate.http leaves its URL on the scenario's request
    * url baseUrl
    * if (differences.length > 0) karate.fail(differences.length + ' answer(s) in ' + side + ' domain ' + domainId + ' differ from the expected:\n  ' + differences.join('\n  '))
    * def checked = counter.n
    * karate.log('compared', checked, 'answers in', side, 'domain', domainId)
