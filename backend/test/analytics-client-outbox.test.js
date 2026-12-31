'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const { createAnalyticsClientOutboxRouter } = require('../routes/analytics-client-outbox.routes');

test('outbox reports require a session and accept only bounded counts', async (t) => {
    const calls = [];
    const app = express();
    app.use(express.json());
    app.use((req, _res, next) => {
        if (req.get('x-user')) req.authSession = { user: req.get('x-user') };
        next();
    });
    app.use('/outbox', createAnalyticsClientOutboxRouter({
        pool: { execute: async (_sql, params) => calls.push(params) }
    }));
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve) => server.close(resolve)));
    const post = (body, user = '0500000000') => fetch(`http://127.0.0.1:${server.address().port}/outbox`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', ...(user ? { 'x-user': user } : {}) },
        body: JSON.stringify(body)
    });
    const report = { deviceId: 'dev_1798632000000_0123456789abcdef', pending: 4, retrying: 2 };
    assert.equal((await post(report, null)).status, 401);
    assert.equal((await post({ ...report, retrying: 5 })).status, 400);
    assert.equal((await post({ ...report, pending: -1 })).status, 400);
    assert.equal((await post({ ...report, pending: 1.5 })).status, 400);
    assert.equal((await post({ ...report, payload: 'private' })).status, 400);
    assert.equal((await post(report)).status, 202);
    assert.deepEqual(calls, [[report.deviceId, '0500000000', 4, 2]]);
});
