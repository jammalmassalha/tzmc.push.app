const test = require('node:test');
const assert = require('node:assert/strict');

const { __test__ } = require('../dist/middleware/phone-audit.middleware');

test('phone audit identifies the authenticated application user', () => {
  assert.equal(
    __test__.resolveAuditUserId({
      authUser: 'staff-1',
      user: { id: 'legacy-user' },
    }),
    'staff-1',
  );
  assert.equal(
    __test__.resolveAuditUserId({ resolvedUser: 'staff-2' }),
    'staff-2',
  );
});

test('phone audit request previews redact identity and credential fields', () => {
  const preview = __test__.previewRequestBody({
    user: '0546799693',
    birthYear: '1980',
    password: 'not-a-real-password',
    token: 'not-a-real-token',
    action: 'verify',
  });

  assert.doesNotMatch(preview, /0546799693|1980|not-a-real/);
  assert.match(preview, /"action":"verify"/);
});
