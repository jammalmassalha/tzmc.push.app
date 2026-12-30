const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const { saveLoginRegistration } = require('../services/subscribe-registration');
const { registerAuthController } = require('../controllers/auth.controller');

function setup({ initialUser, databaseFailure = false, sheetFailure = false } = {}) {
    const records = new Map(initialUser ? [['0500000000', { ...initialUser }]] : []);
    const events = [];
    const mysqlLogsService = {
        ensureSubscribeTable: async () => {},
        pool: {
            execute: async (sql, params) => {
                events.push('database');
                if (databaseFailure) throw new Error('database unavailable');
                assert.match(sql, /ON DUPLICATE KEY UPDATE `User` = `User`/);
                const insert = sql.match(/INSERT INTO `Subscribe`\s*\(([\s\S]*?)\)\s*VALUES\s*\(([\s\S]*?)\)\s*ON DUPLICATE/);
                assert.ok(insert, 'expected subscriber insert');
                const columns = [...insert[1].matchAll(/`([^`]+)`/g)].map((match) => match[1]);
                const values = insert[2].replace('NOW()', 'NOW').split(',').map((value) => value.trim());
                assert.equal(columns.length, values.length);
                const fields = Object.fromEntries(columns.map((column, index) => [column, values[index]]));
                for (const column of ['PushType', 'AuthJson', 'AuthJsonPc', 'FullName', 'ExeptionName', 'Upic', '2FA', 'FlutterMobile', 'FlutterWeb', 'YearOfBirth', 'UserName']) {
                    assert.equal(fields[column], "''", `${column} must have an explicit value`);
                }
                assert.equal(fields.Staus, "'0'");
                assert.equal(fields.ExeptionStatus, "'0'");
                if (!records.has(params[0])) {
                    records.set(params[0], { Staus: '0', ExeptionStatus: '0', FullName: '' });
                }
            }
        },
        setAuthCode: async (user, code) => {
            events.push('code');
            records.get(user).code = code;
            return true;
        }
    };
    const registration = {
        mysqlLogsService,
        user: '0500000000',
        code: '123456',
        ttlSeconds: 300,
        sheetUrl: 'https://sheet.invalid',
        sheetToken: 'test-token',
        fetchWithRetry: async (_url, options) => {
            events.push('sheet');
            assert.equal(JSON.parse(options.body).action, 'set_login_code');
            return { ok: true, json: async () => ({ result: sheetFailure ? 'error' : 'success' }) };
        },
        storeLocally: () => { events.push('local'); }
    };
    return { records, events, registration };
}

test('new login creates a restricted subscriber in MySQL and saves the sheet registration', async () => {
    const { records, events, registration } = setup();
    await saveLoginRegistration(registration);
    assert.deepEqual(records.get(registration.user), {
        Staus: '0', ExeptionStatus: '0', FullName: '', code: '123456'
    });
    assert.deepEqual(events, ['database', 'code', 'sheet', 'local']);
});

test('repeated login preserves the existing subscriber status and details', async () => {
    const { records, registration } = setup({
        initialUser: { Staus: '1', ExeptionStatus: '1', FullName: 'Existing User' }
    });
    await saveLoginRegistration(registration);
    assert.deepEqual(records.get(registration.user), {
        Staus: '1', ExeptionStatus: '1', FullName: 'Existing User', code: '123456'
    });
});

test('registration failure prevents successful completion', async () => {
    for (const options of [{ databaseFailure: true }, { sheetFailure: true }]) {
        const { registration, events } = setup(options);
        await assert.rejects(saveLoginRegistration(registration));
        assert.ok(!events.includes('local'));
    }
});

test('request-code sends SMS only after both registration writes succeed', async (t) => {
    const app = express();
    app.use(express.json());
    const { registration, events } = setup();
    registerAuthController(app, {
        normalizeUserCandidate: (value) => String(value || '').trim(),
        SESSION_USER_PATTERN: /^05\d{8}$/,
        ensureRegistrationFlowOnly: () => ({ ok: true }),
        consumeRateLimitEntry: () => ({ allowed: true }),
        authCodeRequestRateLimitByUser: new Map(),
        AUTH_CODE_REQUEST_RATE_LIMIT_MAX_PER_IP: 10,
        AUTH_CODE_REQUEST_RATE_LIMIT_MAX_PER_USER: 10,
        AUTH_CODE_VERIFY_RATE_LIMIT_MAX_PER_IP: 10,
        AUTH_CODE_RATE_LIMIT_WINDOW_MS: 60000,
        generateAuthCode: () => registration.code,
        prepareLoginDirectory: async () => { events.push('directory'); },
        setAuthCodeOnSubscribeSheet: () => saveLoginRegistration(registration),
        sendAuthCodeSms: async () => { events.push('sms'); },
        AUTH_CODE_TTL_SECONDS: 300,
        requireAuthorizedUser: () => (_req, _res, next) => next()
    });
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve, reject) => server.close((err) => err ? reject(err) : resolve())));
    const response = await fetch(`http://127.0.0.1:${server.address().port}/auth/session/request-code`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ user: registration.user })
    });
    assert.equal(response.status, 200);
    assert.deepEqual(events, ['directory', 'database', 'code', 'sheet', 'local', 'sms']);

    events.length = 0;
    registration.fetchWithRetry = async () => ({ ok: false, status: 503 });
    const failedResponse = await fetch(`http://127.0.0.1:${server.address().port}/auth/session/request-code`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ user: registration.user })
    });
    assert.equal(failedResponse.status, 502);
    assert.ok(!events.includes('sms'));
});

test('directory failure prevents registration code and SMS', async (t) => {
    const app = express();
    app.use(express.json());
    const events = [];
    registerAuthController(app, {
        normalizeUserCandidate: (value) => String(value || '').trim(),
        SESSION_USER_PATTERN: /^05\d{8}$/,
        ensureRegistrationFlowOnly: () => ({ ok: true }),
        consumeRateLimitEntry: () => ({ allowed: true }),
        AUTH_CODE_REQUEST_RATE_LIMIT_MAX_PER_IP: 10,
        AUTH_CODE_VERIFY_RATE_LIMIT_MAX_PER_IP: 10,
        AUTH_CODE_RATE_LIMIT_WINDOW_MS: 60000,
        prepareLoginDirectory: async () => { throw new Error('directory unavailable'); },
        generateAuthCode: () => { events.push('generate'); return '123456'; },
        setAuthCodeOnSubscribeSheet: async () => { events.push('store'); },
        sendAuthCodeSms: async () => { events.push('sms'); },
        requireAuthorizedUser: () => (_req, _res, next) => next()
    });
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve, reject) => server.close((err) => err ? reject(err) : resolve())));
    const response = await fetch(`http://127.0.0.1:${server.address().port}/auth/session/request-code`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ user: '0500000000' })
    });
    assert.equal(response.status, 502);
    assert.deepEqual(events, []);
});
