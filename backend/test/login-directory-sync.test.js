const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const { syncLoginDirectory } = require('../services/login-directory-sync');
const { registerAuthController } = require('../controllers/auth.controller');

const user = '0500000000';
const found = {
    status: '1',
    user: { FullName: 'Test User', UserName: 'TEST', UserID: '12345', YearOfBirth: '1985', ProfilePicturePath: 'image.jpg' },
    picUrl: '/uploads/users/image.jpg'
};
const missing = {
    status: '0',
    user: { FullName: '', UserName: '', UserID: '', YearOfBirth: '' },
    error: 'Photo not found'
};

function harness(payload, options = {}) {
    const calls = [];
    return {
        calls,
        args: {
            user,
            directoryUrl: 'http://example.test/user-details',
            fetchWithRetry: async (url, request) => {
                calls.push({ url, request });
                if (options.fetchError) throw new Error('unavailable');
                return { ok: options.ok !== false, json: async () => payload };
            },
            mysqlLogsService: { pool: {
                execute: async (sql, params) => {
                    calls.push({ sql, params });
                    return [{ affectedRows: options.affectedRows ?? 1 }];
                }
            } }
        }
    };
}

test('directory result saves status and details without modifying profile picture or exception status', async () => {
    const { args, calls } = harness(found);
    await syncLoginDirectory(args);
    assert.deepEqual(JSON.parse(calls[0].request.body), { username: user });
    assert.deepEqual(calls[1].params, ['1', 'Test User', '1985', 'TEST', '12345', user]);
    assert.doesNotMatch(calls[1].sql, /Upic|ExeptionStatus|ProfilePicturePath/);
    assert.match(calls[1].sql, /`DirectoryStatusManaged` = 1/);
});

test('not-found result saves status 0 even if picture fetching failed', async () => {
    const { args, calls } = harness(missing);
    await syncLoginDirectory(args);
    assert.deepEqual(calls[1].params, ['0', '', '', '', '', user]);
    assert.match(calls[1].sql, /COALESCE\(NULLIF/);
});

test('invalid or unavailable directory response never changes the database', async () => {
    for (const [payload, options] of [[{}, {}], [{ ...found, status: 'unknown' }, {}],
        [{ ...found, user: { ...found.user, UserID: '' } }, {}], [found, { ok: false }], [found, { fetchError: true }]]) {
        const { args, calls } = harness(payload, options);
        await assert.rejects(syncLoginDirectory(args));
        assert.equal(calls.length, 1);
    }
    await assert.rejects(syncLoginDirectory(harness(found, { affectedRows: 0 }).args), /Subscriber not found/);
});

test('OTP verification syncs directory before session; invalid codes do not query directory', async (t) => {
    let otpValid = true;
    let directoryFails = false;
    const calls = [];
    const app = express();
    app.use(express.json());
    registerAuthController(app, {
        normalizeUserCandidate: (value) => String(value || '').trim(),
        normalizeAuthCode: (value) => String(value || '').trim(),
        SESSION_USER_PATTERN: /^05\d{8}$/,
        AUTH_CODE_PATTERN: /^\d{6}$/,
        SESSION_SIGNING_SECRET: 'test-secret',
        ensureRegistrationFlowOnly: () => ({ ok: true }),
        consumeRateLimitEntry: () => ({ allowed: true }),
        AUTH_CODE_REQUEST_RATE_LIMIT_MAX_PER_IP: 10,
        AUTH_CODE_VERIFY_RATE_LIMIT_MAX_PER_IP: 10,
        AUTH_CODE_VERIFY_RATE_LIMIT_MAX_PER_USER: 10,
        AUTH_CODE_RATE_LIMIT_WINDOW_MS: 60000,
        verifyAuthCodeFromSubscribeSheet: async () => otpValid,
        syncLoginDirectory: async () => {
            calls.push('directory');
            if (directoryFails) throw new Error('directory unavailable');
        },
        mysqlLogsService: { checkAuth: async () => ({ status: 'success', isRestricted: true }) },
        createSessionToken: () => { calls.push('session'); return { token: 'test', expiresAt: 1, csrfToken: 'test' }; },
        setSessionCookie: () => { calls.push('cookie'); },
        requireAuthorizedUser: () => (_req, _res, next) => next()
    });
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve, reject) => server.close((err) => err ? reject(err) : resolve())));
    const post = () => fetch(`http://127.0.0.1:${server.address().port}/auth/session/verify-code`, {
        method: 'POST', headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ user, code: '123456' })
    });
    otpValid = false;
    assert.equal((await post()).status, 401);
    assert.deepEqual(calls, []);
    otpValid = true;
    directoryFails = true;
    assert.equal((await post()).status, 502);
    assert.deepEqual(calls, ['directory']);
    calls.length = 0;
    directoryFails = false;
    const res = await post();
    assert.equal(res.status, 200);
    assert.equal((await res.json()).isRestricted, true);
    assert.deepEqual(calls, ['directory', 'session', 'cookie']);
});
