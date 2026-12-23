const test = require('node:test');
const assert = require('node:assert/strict');

const { getRateLimitIpKey } = require('../utils/rate-limit-ip-key');

test('rate-limit key generator groups IPv6 addresses by subnet', () => {
  const first = getRateLimitIpKey({ ip: '2001:db8:abcd:1200::1' });
  const second = getRateLimitIpKey({ ip: '2001:db8:abcd:12ff::2' });

  assert.equal(first, second);
  assert.match(first, /\/56$/);
});

test('rate-limit key generator uses the socket address when Express IP is missing', () => {
  assert.equal(
    getRateLimitIpKey({ socket: { remoteAddress: '192.0.2.10' } }),
    '192.0.2.10',
  );
  assert.equal(getRateLimitIpKey({}), 'unknown');
});
