const test = require('node:test');
const assert = require('node:assert/strict');

const { getMysqlTlsOptions } = require('../utils/mysql-tls-options');

test('remote MySQL connections use certificate-verified TLS by default', () => {
  assert.deepEqual(getMysqlTlsOptions({}, 'db.example.com'), {
    ssl: { rejectUnauthorized: true },
  });
});

test('local MySQL remains unencrypted unless TLS is explicitly enabled', () => {
  assert.deepEqual(getMysqlTlsOptions({}, '127.0.0.1'), { ssl: false });
  assert.deepEqual(getMysqlTlsOptions({ DB_SSL: 'true' }, 'localhost'), {
    ssl: { rejectUnauthorized: true },
  });
});

test('MySQL TLS accepts an inline CA certificate', () => {
  const ca = '-----BEGIN CERTIFICATE-----\nexample\n-----END CERTIFICATE-----';
  assert.deepEqual(getMysqlTlsOptions({ MYSQL_SSL_CA: ca }, 'db.example.com'), {
    ssl: { rejectUnauthorized: true, ca },
  });
});
