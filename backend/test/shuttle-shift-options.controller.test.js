const test = require('node:test');
const assert = require('node:assert/strict');

const { registerShuttleShiftOptionsRoutes } = require('../controllers/shuttle-shift-options.controller');

function createHarness({ adminUsers = new Set(), dbPool } = {}) {
  const routes = {};
  const app = {
    get: (_paths, ...handlers) => { routes.get = handlers; },
    post: (_paths, ...handlers) => { routes.post = handlers; },
    put: (_paths, ...handlers) => { routes.put = handlers; }
  };
  const requireAuthorizedUser = () => (req, _res, next) => {
    req.resolvedUser = req.authUser || req.user || '';
    next();
  };
  registerShuttleShiftOptionsRoutes(app, { dbPool, requireAuthorizedUser, adminUsers });
  return routes;
}

function createResponse() {
  return {
    statusCode: 200,
    body: null,
    status(code) {
      this.statusCode = code;
      return this;
    },
    json(body) {
      this.body = body;
      return this;
    }
  };
}

test('GET returns configured times and admin capability for the authenticated user', async () => {
  const dbPool = {
    execute: async () => [[{ time_value: '06:00' }, { time_value: '22:00' }]]
  };
  const routes = createHarness({ dbPool, adminUsers: new Set(['0500000001']) });
  const req = { authUser: '0500000001', resolvedUser: '0500000001' };
  const res = createResponse();

  await routes.get[1](req, res);

  assert.equal(res.body.result, 'success');
  assert.equal(res.body.canManage, true);
  assert.deepEqual(res.body.options, [
    { label: '06:00', submitValue: "'06:00" },
    { label: '22:00', submitValue: "'22:00" }
  ]);
});

test('PUT rejects non-admin users before touching the database', async () => {
  let databaseTouched = false;
  const dbPool = {
    getConnection: async () => {
      databaseTouched = true;
      throw new Error('Should not be reached');
    }
  };
  const routes = createHarness({ dbPool, adminUsers: new Set(['0500000001']) });
  const req = {
    user: '0500000002',
    authUser: '0500000002',
    body: { times: ['06:00'] }
  };
  const res = createResponse();

  await routes.put[0](req, res, () => routes.put[1](req, res));

  assert.equal(res.statusCode, 403);
  assert.equal(res.body.result, 'error');
  assert.equal(databaseTouched, false);
});

test('PUT rejects a claimed admin identity without an authenticated session', async () => {
  let databaseTouched = false;
  const dbPool = {
    getConnection: async () => {
      databaseTouched = true;
      throw new Error('Should not be reached');
    }
  };
  const routes = createHarness({ dbPool, adminUsers: new Set(['0500000001']) });
  const req = { user: '0500000001', body: { times: ['06:00'] } };
  const res = createResponse();

  await routes.put[0](req, res, () => routes.put[1](req, res));

  assert.equal(res.statusCode, 401);
  assert.equal(res.body.result, 'error');
  assert.equal(databaseTouched, false);
});

test('PUT saves the admin-defined order in a transaction', async () => {
  let rows = [];
  let committed = false;
  const dbPool = {
    getConnection: async () => ({
      beginTransaction: async () => {},
      execute: async (sql, params = []) => {
        if (sql.startsWith('DELETE')) rows = [];
        if (sql.startsWith('INSERT')) rows.push({ time_value: params[0], sort_order: params[1] });
      },
      commit: async () => { committed = true; },
      rollback: async () => {},
      release: () => {}
    }),
    execute: async () => [[...rows].sort((a, b) => a.sort_order - b.sort_order)]
  };
  const routes = createHarness({ dbPool, adminUsers: new Set(['0500000001']) });
  const req = {
    authUser: '0500000001',
    resolvedUser: '0500000001',
    body: { times: ['22:00', '05:30'] }
  };
  const res = createResponse();

  await routes.put[1](req, res);

  assert.equal(committed, true);
  assert.equal(res.body.result, 'success');
  assert.deepEqual(res.body.options, [
    { label: '22:00', submitValue: "'22:00" },
    { label: '05:30', submitValue: "'05:30" }
  ]);
});
