'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const { createAnalyticsClientEventsRouter } = require('../routes/analytics-client-events.routes');

test('scanner events require a session, reject scanned content, and are idempotent', async (t) => {
    const stored = new Map();
    const app = express();
    app.use(express.json());
    app.use((req, _res, next) => {
        if (req.get('x-user')) req.authSession = { user: req.get('x-user') };
        next();
    });
    app.use('/events', createAnalyticsClientEventsRouter({
        pool: { execute: async (_sql, [user, id, type]) => {
            const key = `${user}:${id}`;
            if (!stored.has(key)) stored.set(key, type);
        } }
    }));
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve) => server.close(resolve)));
    const post = (body, user = '0500000000') => fetch(`http://127.0.0.1:${server.address().port}/events`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', ...(user ? { 'x-user': user } : {}) },
        body: JSON.stringify(body)
    });
    const event = { eventId: '0123456789abcdef0123456789abcdef', eventType: 'barcode' };
    assert.equal((await post(event, null)).status, 401);
    assert.equal((await post({ ...event, scannedValue: 'private' })).status, 400);
    assert.equal((await post({ ...event, eventId: 'invalid' })).status, 400);
    assert.equal((await post({ ...event, eventType: 'other' })).status, 400);
    assert.equal((await post(event)).status, 202);
    assert.equal((await post(event)).status, 202);
    assert.equal(stored.size, 1);
    assert.equal(stored.get('0500000000:0123456789abcdef0123456789abcdef'), 'barcode');
    assert.equal((await post({ eventId: '1123456789abcdef0123456789abcdef', eventType: 'pushOpen' })).status, 202);
    assert.equal((await post({ eventId: '2123456789abcdef0123456789abcdef', eventType: 'pushForegroundReceived' })).status, 202);
});
