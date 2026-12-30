'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const { createAnalyticsDashboardRouter, parseRange } = require('../routes/analytics-dashboard.routes');

async function setup(t, options = {}) {
    const calls = [];
    const pool = {
        async execute(sql, params) {
            calls.push({ sql, params });
            if (options.auditFailure && sql.includes('AnalyticsDashboardAudit')) throw new Error('audit unavailable');
            if (sql.includes('Subscribe')) return [[{ total: 5, approved: 2, statusZero: 3, registered: 1 }]];
            return [{ affectedRows: 1 }];
        }
    };
    const app = express();
    app.use((req, _res, next) => {
        if (req.headers['x-test-user']) req.authSession = { user: req.headers['x-test-user'] };
        req.authUser = req.headers['x-spoof-user'];
        next();
    });
    app.use('/api/admin/dashboard', createAnalyticsDashboardRouter({
        pool, now: () => new Date('2026-12-30T12:00:00Z'), ...options
    }));
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve) => server.close(resolve)));
    const request = (path, user, extraHeaders = {}) => fetch(`http://127.0.0.1:${server.address().port}/api/admin/dashboard${path}`, {
        headers: { ...(user ? { 'x-test-user': user } : {}), ...extraHeaders }
    });
    return { calls, request };
}

test('only allowlisted session identities can query and all attempts are audited', async (t) => {
    const { request, calls } = await setup(t);
    for (const user of ['0546799693', '0505203520']) {
        const response = await request('/summary?range=7d', user);
        assert.equal(response.status, 200);
        assert.deepEqual((await response.json()).users, { total: 5, approved: 2, statusZero: 3, registered: 1 });
    }
    assert.equal((await request('/summary', '0500000000')).status, 403);
    assert.equal((await request('/summary', null, { 'x-spoof-user': '0546799693' })).status, 401);
    assert.equal(calls.filter((call) => call.sql.includes('AnalyticsDashboardAudit')).length, 4);
    assert.equal(calls.filter((call) => call.sql.includes('FROM `Subscribe`')).length, 2);
    assert.deepEqual(calls[1].params, ['2026-12-24 00:00:00', '2026-12-31 00:00:00']);
});

test('audit failure prevents dashboard access', async (t) => {
    const { request, calls } = await setup(t, { auditFailure: true });
    assert.equal((await request('/summary', '0546799693')).status, 503);
    assert.equal((await request('/summary', '0500000000')).status, 403);
    assert.equal(calls.filter((call) => call.sql.includes('FROM `Subscribe`')).length, 0);
});

test('configured allowlist and account restriction are enforced', async (t) => {
    const { request } = await setup(t, {
        adminUserIds: '0505203520',
        restrictedGate: (_req, res) => res.status(403).json({ error: 'Restricted account' })
    });
    assert.equal((await request('/summary', '0546799693')).status, 403);
    const restricted = await request('/summary', '0505203520');
    assert.equal(restricted.status, 403);
    assert.equal((await restricted.json()).error, 'Restricted account');
});

test('time ranges use UTC dates and reject invalid custom ranges', () => {
    const now = new Date('2026-12-30T15:00:00Z');
    assert.equal(parseRange({ range: 'today' }, now).start, '2026-12-30T00:00:00.000Z');
    assert.equal(parseRange({ range: '30d' }, now).start, '2026-12-01T00:00:00.000Z');
    assert.equal(parseRange({ range: 'custom', start: '2026-12-01', end: '2026-12-30' }, now).endExclusive, '2026-12-31T00:00:00.000Z');
    assert.throws(() => parseRange({ range: 'custom', start: '2026-02-30', end: '2026-03-01' }, now));
    assert.throws(() => parseRange({ range: '__proto__' }, now));
    assert.throws(() => parseRange({ range: '7d', platform: 'ios' }, now), /Unsupported filter/);
});
