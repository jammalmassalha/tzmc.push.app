'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const { createAnalyticsDashboardRouter, parseRange } = require('../routes/analytics-dashboard.routes');
const { createAnalyticsAdminChecker } = require('../services/analytics-access');
const { registerAuthController } = require('../controllers/auth.controller');

async function setup(t, options = {}) {
    const calls = [];
    const pool = {
        async execute(sql, params) {
            calls.push({ sql, params });
            if (options.auditFailure && sql.includes('AnalyticsDashboardAudit')) throw new Error('audit unavailable');
            if (sql.includes('FROM `AnalyticsDashboardAudit`')) {
                return [[{ Actor: '=1+1', IpAddress: '127.0.0.1', Route: '/summary', Filters: '{}', Allowed: 1, CreatedAt: '2026-12-30' }]];
            }
            if (sql.includes('GROUP BY day')) return [[{ day: '2026-12-29', registered: 4 }]];
            if (sql.includes('Subscribe')) return [[{ total: 5, approved: 2, statusZero: 3, registered: 1 }]];
            if (sql.includes('FROM `AnalyticsUserActivity`') && sql.includes('WHERE `UserId`')) return [[{ ActivityDate: '2026-12-30', SmsLogins: 1, WindowsLogins: 0 }]];
            if (sql.includes('FROM `AnalyticsUserActivity`')) return [[{ dau: 1, wau: 2, mau: 2, smsLogins: 1, windowsLogins: 0 }]];
            if (sql.includes('MessageActivities')) return [[{ sent: 4, delivered: 3, read: 2, unread: 2, grouped: 1, attachments: 1 }]];
            if (sql.includes('helpdesk_tickets')) return [[{ tickets: 3, terminal: 1, open: 2 }]];
            if (sql.includes('password_reset_requests')) throw new Error('table unavailable');
            if (sql.includes('shuttle_orders')) return [[{ bookings: 2, pending: 1, processing: 0, failed: 0, synced: 1 }]];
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

test('registration timeseries fills missing days and is audited', async (t) => {
    const { request, calls } = await setup(t);
    const response = await request('/timeseries?range=7d', '0546799693');
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.registration.length, 7);
    assert.deepEqual(body.registration[5], { day: '2026-12-29', registered: 4 });
    assert.deepEqual(body.registration[6], { day: '2026-12-30', registered: 0 });
    assert.equal(calls[0].params[2], '/timeseries');
});

test('breakdowns distinguish missing telemetry from zero and use selected period', async (t) => {
    const { request, calls } = await setup(t);
    const response = await request('/breakdowns?range=7d', '0546799693');
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.sections.messages.counts.sent, 4);
    assert.equal(body.sections.activity.counts.dau, 1);
    assert.equal(body.sections.helpdesk.counts.open, 2);
    assert.deepEqual(body.sections.passwordReset, { available: false });
    assert.equal(body.sections.shuttle.counts.bookings, 2);
    const message = calls.find((call) => call.sql.includes('MessageActivities'));
    assert.deepEqual(message.params, [Date.parse('2026-12-24T00:00:00Z'), Date.parse('2026-12-31T00:00:00Z')]);
});

test('audit export is authorized, audited, bounded, and CSV-safe', async (t) => {
    const { request, calls } = await setup(t);
    assert.equal((await request('/audit/export?format=csv', '0500000000')).status, 403);
    const response = await request('/audit/export?format=csv', '0546799693');
    assert.equal(response.status, 200);
    assert.match(await response.text(), /"'=1\+1"/);
    assert.match(calls.find((call) => call.sql.includes('FROM `AnalyticsDashboardAudit`')).sql, /LIMIT 1000/);
});

test('user activity lookup validates identifiers and records the requested user in audit', async (t) => {
    const { request, calls } = await setup(t);
    assert.equal((await request('/user-activity?userId=invalid', '0546799693')).status, 400);
    const response = await request('/user-activity?userId=0500000000&range=7d', '0546799693');
    assert.equal(response.status, 200);
    assert.equal((await response.json()).rows.length, 1);
    const audit = calls.filter((call) => call.sql.includes('INSERT INTO `AnalyticsDashboardAudit`')).at(-1);
    assert.equal(JSON.parse(audit.params[3]).userId, '0500000000');
    assert.deepEqual(calls.at(-1).params, ['0500000000', '2026-12-24', '2026-12-31']);
});

test('worker status is available only through the audited admin route', async (t) => {
    const { request } = await setup(t, {
        workerStatus: () => ({ shuttle: { running: true, lastPollAt: '2026-12-30T12:00:00Z' } })
    });
    assert.equal((await request('/workers', '0500000000')).status, 403);
    const response = await request('/workers', '0546799693');
    assert.equal(response.status, 200);
    assert.equal((await response.json()).workers.shuttle.running, true);
});

test('configured allowlist and account restriction are enforced', async (t) => {
    const { request } = await setup(t, {
        adminUserIds: '0505203520',
        isRestricted: async () => true
    });
    assert.equal((await request('/summary', '0546799693')).status, 403);
    const restricted = await request('/summary', '0505203520');
    assert.equal(restricted.status, 403);
    assert.equal((await restricted.json()).error, 'Forbidden');
});

test('session capability uses the configured allowlist and fails closed on unknown status', async (t) => {
    const app = express();
    let status = { status: 'success', isRestricted: false };
    app.use((req, _res, next) => {
        req.authUser = req.get('x-user');
        next();
    });
    registerAuthController(app, {
        normalizeUserCandidate: (value) => String(value || '').trim(),
        requireAuthorizedUser: () => (_req, _res, next) => next(),
        mysqlLogsService: { checkAuth: async () => status },
        isAnalyticsAdmin: createAnalyticsAdminChecker('0505203520')
    });
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve) => server.close(resolve)));
    const capability = async (user) => {
        const response = await fetch(`http://127.0.0.1:${server.address().port}/auth/session`, {
            headers: { 'x-user': user }
        });
        return (await response.json()).canViewAnalytics;
    };
    assert.equal(await capability('0505203520'), true);
    assert.equal(await capability('0546799693'), false);
    status = { status: 'success', isRestricted: true };
    assert.equal(await capability('0505203520'), false);
    status = { status: 'error' };
    assert.equal(await capability('0505203520'), false);
    assert.equal(createAnalyticsAdminChecker('')('0505203520'), false);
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
