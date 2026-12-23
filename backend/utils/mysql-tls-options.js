const fs = require('node:fs');

function isEnabled(value) {
    return ['1', 'true', 'yes', 'on'].includes(String(value || '').trim().toLowerCase());
}

function getMysqlTlsOptions(env = {}, host = '') {
    const normalizedHost = String(host).trim().toLowerCase().replace(/^\[|\]$/g, '');
    const localHosts = new Set(['localhost', '127.0.0.1', '::1']);
    const explicitlyEnabled = isEnabled(
        env.LOGS_DB_SSL_ENABLED || env.MYSQL_SSL_ENABLED || env.DB_SSL
    );

    if (localHosts.has(normalizedHost) && !explicitlyEnabled) {
        return { ssl: false };
    }

    const caValue = String(
        env.LOGS_DB_SSL_CA || env.MYSQL_SSL_CA || env.DB_SSL_CA || ''
    ).trim();
    const ssl = { rejectUnauthorized: true };
    if (caValue) {
        ssl.ca = caValue.includes('-----BEGIN CERTIFICATE-----')
            ? caValue
            : fs.readFileSync(caValue, 'utf8');
    }
    return { ssl };
}

module.exports = { getMysqlTlsOptions };
