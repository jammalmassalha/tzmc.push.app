const test = require('node:test');
const assert = require('node:assert/strict');

const {
  parseAllowedOrigins,
  isCorsOriginAllowed,
} = require('../utils/cors-origin-policy');

test('CORS policy allows an explicitly configured origin even if host guard is narrower', () => {
  const allowedOrigins = parseAllowedOrigins(
    'https://app.tzmc.app,invalid-origin',
  );
  const isAllowedHost = (hostname) => hostname === 'tzmc.app';

  assert.equal(
    isCorsOriginAllowed(
      'https://app.tzmc.app',
      allowedOrigins,
      isAllowedHost,
    ),
    true,
  );
  assert.equal(
    isCorsOriginAllowed(
      'https://evil.example',
      allowedOrigins,
      isAllowedHost,
    ),
    false,
  );
});

test('CORS policy continues to allow hosts accepted by the host guard', () => {
  const isAllowedHost = (hostname) => hostname.endsWith('.tzmc.app');

  assert.equal(
    isCorsOriginAllowed(
      'https://staff.tzmc.app',
      new Set(),
      isAllowedHost,
    ),
    true,
  );
  assert.equal(isCorsOriginAllowed('', new Set(), isAllowedHost), true);
});

test('CORS explicit origins are normalized and matched exactly', () => {
  const allowedOrigins = parseAllowedOrigins('https://app.tzmc.app/path');

  assert.equal(allowedOrigins.has('https://app.tzmc.app'), true);
  assert.equal(
    isCorsOriginAllowed(
      'https://sub.app.tzmc.app',
      allowedOrigins,
      () => false,
    ),
    false,
  );
});
