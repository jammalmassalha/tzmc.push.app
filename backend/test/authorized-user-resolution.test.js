const test = require('node:test');
const assert = require('node:assert/strict');

const { resolveAuthorizedUser } = require('../utils/authorized-user-resolution');

const normalizeUserCandidate = (value) => String(value || '').trim().toLowerCase();

test('authorization rejects a requested identity when there is no authenticated session', () => {
  assert.deepEqual(
    resolveAuthorizedUser(
      {},
      'attacker-selected-user',
      { required: false },
      normalizeUserCandidate,
    ),
    {
      user: '',
      error: 'Authentication required',
      status: 401,
    },
  );
});

test('authorization resolves the identity only from the authenticated session', () => {
  assert.deepEqual(
    resolveAuthorizedUser(
      { authUser: '0546799693' },
      '',
      { required: true },
      normalizeUserCandidate,
    ),
    {
      user: '0546799693',
      error: '',
      status: 200,
    },
  );
});

test('authorization rejects a request identity that differs from the session', () => {
  assert.equal(
    resolveAuthorizedUser(
      { authUser: '0546799693' },
      '0500000001',
      {},
      normalizeUserCandidate,
    ).status,
    403,
  );
});
