const test = require('node:test');
const assert = require('node:assert/strict');

const { getConfig } = require('../../run_migration');

test('migration uses verified TLS for a remote database', () => {
    const config = getConfig({ LOGS_DB_HOST: 'db.example.com', LOGS_DB_PASSWORD: 'test' });
    assert.deepEqual(config.ssl, { rejectUnauthorized: true });
});

test('migration can enable verified TLS and specify a CA for a local database', () => {
    const ca = '-----BEGIN CERTIFICATE-----\nexample\n-----END CERTIFICATE-----';
    const config = getConfig({ LOGS_DB_SSL_ENABLED: 'true', LOGS_DB_SSL_CA: ca });
    assert.deepEqual(config.ssl, { rejectUnauthorized: true, ca });
});
