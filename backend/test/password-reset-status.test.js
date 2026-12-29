const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const PasswordResetService = require('../src/services/password-reset.service');
const { createPasswordResetStatusHandler } = require('../controllers/password-reset-status.controller');
const { registerReadRoute } = require('../utils/read-route');

test('submitted reset lookup is scoped to the user and includes terminal requests', async () => {
    let query;
    let released = false;
    const service = Object.create(PasswordResetService.prototype);
    service.pool = {
        getConnection: async () => ({
            execute: async (sql, params) => {
                query = { sql, params };
                return [[{ id: 7, status: 'FAILED' }]];
            },
            release: () => { released = true; }
        })
    };

    assert.equal((await service.getLatestSubmittedRequest('alice', 7)).status, 'FAILED');
    assert.deepEqual(query.params, ['alice', 7]);
    assert.match(query.sql, /user_id = \?/);
    assert.match(query.sql, /AND id = \?/);
    assert.match(query.sql, /password_set_at IS NOT NULL/);
    assert.doesNotMatch(query.sql, /status IN \('PENDING', 'VERIFIED'\)/);
    assert.equal(released, true);

    await service.getLatestSubmittedRequest('alice');
    assert.deepEqual(query.params, ['alice']);
    assert.match(query.sql, /ORDER BY id DESC LIMIT 1/);
});

test('status endpoint returns only the authenticated user’s final Windows result', async (t) => {
    const rows = [
        { id: 1, user: 'alice', status: 'FAILED', windows_update_status: 'FAILED', windows_update_response: 'internal details' },
        { id: 2, user: 'alice', status: 'COMPLETED', windows_update_status: 'PENDING', windows_update_response: 'waiting for AD' },
        { id: 3, user: 'bob', status: 'COMPLETED', windows_update_status: 'SUCCESS' }
    ];
    const service = {
        getLatestSubmittedRequest: async (user, requestId) =>
            [...rows].reverse().find((row) =>
                row.user === user && (!requestId || row.id === Number(requestId))) || null
    };
    const app = express();
    app.use(express.json(), (req, _res, next) => {
        req.resolvedUser = req.headers['x-test-user'];
        next();
    });
    registerReadRoute(app, '/reset-password/status', createPasswordResetStatusHandler(service));
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve, reject) => server.close((err) => err ? reject(err) : resolve())));
    const url = `http://127.0.0.1:${server.address().port}/reset-password/status`;
    async function poll(user, requestId) {
        const res = await fetch(url, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', 'X-Test-User': user },
            body: JSON.stringify({ requestId })
        });
        return { status: res.status, body: await res.json() };
    }

    const pending = await poll('alice');
    assert.equal(pending.body.requestId, 2);
    assert.equal(pending.body.response, null);
    const failure = await poll('alice', 1);
    assert.equal(failure.body.response, 'אירעה שגיאה באיפוס הסיסמה. אנא פנה למחלקת מחשוב.');
    assert.equal(JSON.stringify(failure.body).includes('internal details'), false);
    assert.equal((await poll('alice', 3)).body.response, null);
    assert.equal((await poll('bob')).body.response, 'הסיסמה אופסה בהצלחה. ניתן להתחבר עם הסיסמה החדשה.');
    rows[1].windows_update_status = 'IN_PROGRESS';
    assert.equal((await poll('alice')).body.response, null);
    rows[1].status = 'FAILED';
    assert.equal((await poll('alice')).body.response, null);
});
