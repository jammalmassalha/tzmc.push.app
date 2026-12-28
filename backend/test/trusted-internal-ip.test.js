const test = require('node:test');
const assert = require('node:assert/strict');

const {
  parseTrustedInternalIps,
  createTrustedOrAuthorizedMiddleware,
} = require('../utils/trusted-internal-ip');

test('trusted IP list is parsed from a comma-separated env value', () => {
  assert.deepEqual([...parseTrustedInternalIps(' 10.221.120.110, 10.0.0.5 ,')], ['10.221.120.110', '10.0.0.5']);
  assert.equal(parseTrustedInternalIps(undefined).size, 0);
});

test('trusted socket IP passes without a session and receives the requested user', () => {
  const calls = [];
  const middleware = createTrustedOrAuthorizedMiddleware(
    () => (req, res, next) => { calls.push('auth'); next(); },
    parseTrustedInternalIps('10.221.120.110'),
    { candidateKeys: ['user'] },
  );
  const req = {
    socket: { remoteAddress: '::ffff:10.221.120.110' },
    query: {},
    params: {},
    body: { user: '0546799693' },
  };
  let nextCalled = false;
  middleware(req, {}, () => { nextCalled = true; });
  assert.equal(nextCalled, true);
  assert.equal(req.resolvedUser, '0546799693');
  assert.deepEqual(calls, []);
});

test('untrusted callers still go through session authorization', () => {
  let authCalled = false;
  const middleware = createTrustedOrAuthorizedMiddleware(
    () => (req, res, next) => { authCalled = true; next(); },
    parseTrustedInternalIps('10.221.120.110'),
  );
  middleware({ socket: { remoteAddress: '192.168.1.5' }, query: {}, params: {}, body: {} }, {}, () => {});
  assert.equal(authCalled, true);
});
