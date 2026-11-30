// The domain endpoints check-domain-access.feature calls as every admin, with what a private and
// an admin-managed domain answer. Shared by the private-domain and admin-managed features, so
// both sides ask the same questions. Reads come first: the writes add a member and create roles.
// Call it as read('classpath:iomete/helpers/domain/domain-access-calls.js')({ member, plain, searchEnabled })
//   member         a member of the domain, whose roles are read
//   plain          a user who is in neither domain, added as a member by the writes
//   searchEnabled  whether the data catalog answers on this target
function(ctx) {
  var noAccess = { status: 403, errorCode: 'FORBIDDEN', message: 'User does not have access to domain: {d}' };
  // iom-identity's own check, for the domain itself and a member's roles
  var notAMember = { status: 403, errorCode: 'ACCESS_DENIED', message: 'User does not have access to domain: {d}' };
  // the message carries the whole user object, so only its start is fixed
  var noPermission = { status: 403, errorCode: 'FORBIDDEN', messagePrefix: 'Authorization failed: ' };
  var needsDomainManager = { status: 403, errorCode: 'FORBIDDEN' };
  // the admin-managed side answers as it always did, so status and error code are enough there;
  // the private side keeps the message, which tells which guard refused
  var managedRefusal = { status: 403, errorCode: 'FORBIDDEN' };
  // in an admin-managed domain the super admin and a domain manager act as members, and since
  // 4.1.0 nobody else outside the domain gets its default role
  var managedBy = function(answer, others) { return { SUPER_ADMIN: answer, DOMAIN_MANAGER: answer, '*': others }; };
  var calls = [
    { name: 'domain', method: 'get', path: 'api/v1/domains/{d}',
      private: { '*': notAMember }, managed: { '*': 200 } },
    { name: 'members', method: 'get', path: 'api/v1/domains/{d}/members',
      private: { '*': noAccess }, managed: managedBy(200, managedRefusal) },
    { name: 'roles', method: 'get', path: 'api/v1/domains/{d}/roles',
      private: { '*': noAccess }, managed: managedBy(200, managedRefusal) },
    { name: 'catalogs', method: 'get', path: 'api/v1/domains/{d}/spark/settings/catalogs',
      private: { '*': noAccess }, managed: managedBy(200, managedRefusal) },
    { name: 'owners', method: 'get', path: 'api/v1/domains/{d}/owners',
      private: { '*': noAccess },
      managed: managedBy({ status: 404, errorCode: 'NOT_FOUND', message: 'Domain {d} is not private; its owners are managed by admins' }, managedRefusal) },
    { name: "a member's roles", method: 'get', path: 'api/v1/domains/{d}/members/USER/' + ctx.member + '/roles',
      private: { '*': notAMember }, managed: { '*': 200 } },
    { name: 'Spark jobs', method: 'get', path: 'api/v1/domains/{d}/spark/jobs',
      private: { '*': noPermission }, managed: managedBy(200, managedRefusal) },
    { name: 'secrets', method: 'get', path: 'api/v2/domains/{d}/secrets',
      private: { '*': noPermission }, managed: managedBy(200, managedRefusal) },
    { name: 'Spark applications', method: 'get', path: 'api/v1/domains/{d}/spark/applications?start=0',
      private: { '*': noPermission }, managed: managedBy(200, managedRefusal) },
    { name: 'create a role', method: 'post', path: 'api/v1/domains/{d}/roles', body: { name: 'karate-{persona}', permissions: [] },
      private: { '*': noPermission }, managed: managedBy(201, managedRefusal) },
    { name: 'save a secret', method: 'put', path: 'api/v2/domains/{d}/secrets/karate-{persona}', body: { value: 'karate' },
      private: { '*': noPermission }, managed: managedBy(200, managedRefusal) },
    // a second admin adding the same member meets the first one's (409)
    { name: 'add a member', method: 'post', path: 'api/v1/domains/{d}/members', body: [ { type: 'USER', value: ctx.plain } ],
      private: { '*': noPermission }, managed: managedBy([204, 409], 403) },
    { name: 'admin adds a member', method: 'post', path: 'api/v1/admin/domains/{d}/members', body: [ { type: 'USER', value: ctx.plain } ],
      private: managedBy({ status: 403, errorCode: 'ACCESS_DENIED', message: 'Only the owners of a private domain can change its members' }, needsDomainManager),
      managed: managedBy([204, 409], needsDomainManager) }
  ];
  if (ctx.searchEnabled) {
    // iom-catalog keeps iom-core's catalog list for 5 minutes, so a domain created since answers
    // 403 "No catalogs accessible": refused after the domain guard let the admin in, unlike the
    // FORBIDDEN of an admin the guard keeps out
    var searched = { status: [200, 403], check: function(b, s) { return s == 200 || (b.errorCode == 'ACCESS_DENIED' && String(b.errorMessage).indexOf('No catalogs accessible for domain') == 0); } };
    // a read, so it goes before the first write
    calls.splice(calls.findIndex(c => c.method != 'get'), 0, { name: 'data catalog search', method: 'get',
      path: 'api/v2/domains/{d}/data-catalog/typesense/collections/data_assets/documents/search?q=*&query_by=name',
      private: { '*': noPermission }, managed: managedBy(searched, managedRefusal) });
  }
  return calls;
}
