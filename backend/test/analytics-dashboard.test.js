'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const { createAnalyticsDashboardRouter, parseRange } = require('../routes/analytics-dashboard.routes');
const { createAnalyticsAdminChecker, createAnalyticsRestrictionChecker } = require('../services/analytics-access');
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
            if (sql.includes('Subscribe')) return [[{ total: 5, approved: 2, statusZero: 3, registered: 1, previousRegistered: 2, registeredToday: 1, registeredLast7Days: 2, registeredLast30Days: 3 }]];
            if (sql.includes('FROM `AnalyticsUserActivity`') && sql.includes('WHERE `UserId`')) return [[{ ActivityDate: '2026-12-30', SmsLogins: 1, WindowsLogins: 0 }]];
            if (sql.includes('FROM `AnalyticsUserActivity`')) return [[options.noSamples
                ? { dau: 0, wau: 0, mau: 0, smsLogins: 0, windowsLogins: 0 }
                : { dau: 1, wau: 2, mau: 2, smsLogins: 1, windowsLogins: 0 }]];
            if (sql.includes('GROUP BY `AppVersion`')) return [[{ groupKey: '1.0.1', groupCount: 2 }, { groupKey: '1.0.2', groupCount: 1 }]];
            if (sql.includes('FROM `AnalyticsClientActivity`')) return [[{ reportingUsers: 2, android: 1, ios: 1, web: 1, windows: 0, macos: 0, linux: 0, fuchsia: 0 }]];
            if (sql.includes('FROM `AnalyticsClientEvents`')) {
                return [sql.includes("'pushOpen'")
                    ? [{ pushOpen: 2, pushForegroundReceived: 1 }]
                    : [{ barcode: 3, ocr: 2 }]];
            }
            if (sql.includes('FROM `AnalyticsClientOutbox`')) return [[{ reportingDevices: 2, staleDevices: 1, outboxPending: 4, outboxRetrying: 2 }]];
            if (sql.includes('FROM `AnalyticsPushAttempts`')) return [[{ fcmAccepted: 4, fcmFailed: 2, fcmPruned: 1, webPushAccepted: 3, webPushFailed: 0 }]];
            if (sql.includes('FROM `AnalyticsUploadScans`')) return [[options.noSamples
                ? { scanPassed: 0, scanRejected: 0, scanErrors: 0, scanKnownSizes: 0, scanBytes: 0 }
                : { scanPassed: 3, scanRejected: 1, scanErrors: 1, scanKnownSizes: 5, scanBytes: 100 }]];
            if (sql.includes('FROM `AnalyticsHttpLatency`')) return [[{ UpperBoundMs: 250, Requests: 10, RateLimited: 1, ServerErrors: 1 }]];
            if (sql.includes('FROM `AnalyticsHttpErrors`')) return [[{ CorrelationId: 'test-id', Method: 'GET', StatusCode: 503 }]];
            if (sql.includes('FROM `AnalyticsWorkerHeartbeats`')) return [[{ WorkerKind: 'fcm', ageSeconds: 30, fresh: 1 }]];
            if (sql.includes('GROUP BY weekday, hour')) return [[{ weekday: 2, hour: 10, sent: 4 }]];
            if (sql.includes('FROM `MessageActivities`') && sql.includes('ROW_NUMBER()')) {
                return [[options.noSamples
                    ? { readLatencySamples: 0, medianReadLatencyMs: null }
                    : { readLatencySamples: 4, medianReadLatencyMs: 1200 }]];
            }
            if (sql.includes('MessageActivities')) return [[{ sent: 4, delivered: 3, read: 2, unread: 2, grouped: 1, direct: 3, attachments: 1 }]];
            if (sql.includes('JOIN `helpdesk_notes`')) return [[{ firstNoteSamples: 4, firstNoteP50Seconds: 30, firstNoteP90Seconds: 90 }]];
            if (sql.includes('JOIN `helpdesk_status_history`')) return [[{ resolutionSamples: 2, resolutionP50Seconds: 60, resolutionP90Seconds: 120 }]];
            if (sql.includes('AS atRisk')) return [[{ openTickets: 3, atRisk: 1, overdue: 1 }]];
            if (sql.includes('GROUP BY groupKey') && sql.includes('helpdesk_tickets')) return [[{ groupKey: 'IT', groupCount: 3 }]];
            if (sql.includes('helpdesk_tickets')) return [[{ tickets: 3, terminal: 1, open: 2 }]];
            if (sql.includes('password_reset_requests')) {
                if (!options.passwordRows) throw new Error('table unavailable');
                return [sql.includes('GROUP BY groupKey') ? options.passwordRows.errors : [options.passwordRows.summary]];
            }
            if (sql.includes('shuttle_operations_orders') && sql.includes('operationsBacklogPending')) {
                return [[{ operationsBacklogPending: 2, operationsBacklogProcessing: 0, operationsBacklogFailed: 1, operationsOldestBacklogSeconds: 30 }]];
            }
            if (sql.includes('shuttle_operations_orders')) {
                return [[{ operationsOrders: 3, operationsBookingRequests: 2, operationsCancelRequests: 1,
                    operationsPending: 1, operationsProcessing: 0, operationsFailed: 1,
                    operationsSynced: 1, operationsSyncSamples: 1, operationsAvgSyncSeconds: 20 }]];
            }
            if (sql.includes('shuttle_orders') && sql.includes('backlogPending')) {
                return [[{ backlogPending: 2, backlogProcessing: 1, backlogFailed: 1, oldestBacklogSeconds: 60 }]];
            }
            if (sql.includes('shuttle_orders')) return [[{ bookings: 2, pending: 1, processing: 0, failed: 0, synced: 1, syncLagSamples: 1, avgSyncLagSeconds: 5 }]];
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
            assert.deepEqual((await response.json()).users, { total: 5, approved: 2, statusZero: 3, registered: 1, previousRegistered: 2, registeredToday: 1, registeredLast7Days: 2, registeredLast30Days: 3 });
    }
    assert.equal((await request('/summary', '0500000000')).status, 403);
    assert.equal((await request('/summary', null, { 'x-spoof-user': '0546799693' })).status, 401);
    assert.equal(calls.filter((call) => call.sql.includes('AnalyticsDashboardAudit')).length, 4);
    assert.equal(calls.filter((call) => call.sql.includes('FROM `Subscribe`')).length, 2);
    assert.deepEqual(calls[1].params, ['2026-12-24 00:00:00', '2026-12-31 00:00:00', '2026-12-17 00:00:00', '2026-12-24 00:00:00', '2026-12-30 00:00:00', '2026-12-31 00:00:00', '2026-12-24 00:00:00', '2026-12-31 00:00:00', '2026-12-01 00:00:00', '2026-12-31 00:00:00']);
});

test('analytics account access denies missing and unknown subscriber status', async () => {
    let response = { status: 'success', isActive: true };
    const check = createAnalyticsRestrictionChecker({ checkAuth: async () => response });
    assert.equal(await check('0546799693'), false);
    response = { status: 'success', isActive: true, isRestricted: true };
    assert.equal(await check('0546799693'), true);
    response = { status: 'error', message: 'User not registered', isActive: false };
    await assert.rejects(check('0546799693'), /unavailable or inactive/);
    response = { status: 'success' };
    await assert.rejects(check('0546799693'), /unavailable or inactive/);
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

test('registration comparison uses an immediately preceding equal UTC period', async (t) => {
    const { request, calls } = await setup(t);
    for (const [range, expected] of [
        ['today', ['2026-12-30 00:00:00', '2026-12-31 00:00:00', '2026-12-29 00:00:00', '2026-12-30 00:00:00']],
        ['30d', ['2026-12-01 00:00:00', '2026-12-31 00:00:00', '2026-11-01 00:00:00', '2026-12-01 00:00:00']],
        ['custom&start=2026-12-01&end=2026-12-03', ['2026-12-01 00:00:00', '2026-12-04 00:00:00', '2026-11-28 00:00:00', '2026-12-01 00:00:00']]
    ]) {
        assert.equal((await request(`/summary?range=${range}`, '0546799693')).status, 200);
        assert.deepEqual(calls.at(-1).params.slice(0, 4), expected);
    }
});

test('breakdowns distinguish missing telemetry from zero and use selected period', async (t) => {
    const { request, calls } = await setup(t);
    const response = await request('/breakdowns?range=7d', '0546799693');
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.sections.messages.counts.sent, 4);
    assert.equal(body.sections.activity.counts.dau, 1);
    assert.equal(body.sections.platforms.counts.reportingUsers, 2);
    assert.equal(body.sections.platforms.counts.web, 1);
    assert.deepEqual(body.sections.versions.counts, { '1.0.1': 2, '1.0.2': 1 });
    assert.deepEqual(body.sections.scanner.counts, { barcode: 3, ocr: 2 });
    assert.equal(body.sections.clientOutbox.counts.outboxPending, 4);
    assert.equal(body.sections.clientOutbox.counts.staleDevices, 1);
    assert.equal(body.sections.pushClientEvents.counts.pushOpen, 2);
    assert.equal(body.sections.httpHealth.counts.httpP95UpperMs, 250);
    assert.equal(body.sections.httpHealth.counts.httpRateLimited, 1);
    assert.equal(body.sections.activity.counts.stickinessPercent, 50);
    assert.equal(body.sections.messageReadLatency.counts.medianReadLatencyMs, 1200);
    assert.equal(body.sections.messageReadLatency.counts.readLatencySamples, 4);
    assert.equal(body.sections.shuttleBacklog.counts.oldestBacklogSeconds, 60);
    assert.equal(body.sections.shuttle.counts.avgSyncLagSeconds, 5);
    assert.equal(body.sections.shuttleOperations.counts.operationsOrders, 3);
    assert.equal(body.sections.shuttleOperations.counts.operationsBookingRequests, 2);
    assert.equal(body.sections.shuttleOperations.counts.operationsCancelRequests, 1);
    assert.equal(body.sections.shuttleOperations.counts.operationsAvgSyncSeconds, 20);
    assert.equal(body.sections.shuttleOperationsBacklog.counts.operationsOldestBacklogSeconds, 30);
    assert.equal(body.sections.helpdeskFirstNote.counts.firstNoteP50Seconds, 30);
    assert.equal(body.sections.helpdeskResolution.counts.resolutionP90Seconds, 120);
    assert.equal(body.sections.messages.counts.direct, 3);
    assert.equal(body.sections.helpdeskSla.available, false);
    assert.equal(body.sections.workerStream.available, false);
    assert.ok(body.unmeasured.includes('pushDeliveryCtr'));
    assert.ok(body.unmeasured.includes('shuttleOutcomesCapacity'));
    assert.equal(body.sections.uploadScans.counts.scanPassPercent, 75);
    assert.equal(body.sections.uploadScans.counts.scanRejectedPercent, 25);
    assert.equal(body.sections.pushAttempts.counts.fcmAccepted, 4);
    assert.equal(body.sections.pushAttempts.counts.fcmPruned, 1);
    assert.equal(body.sections.helpdesk.counts.open, 2);
    assert.deepEqual(body.sections.helpdeskDepartments.counts, { IT: 3 });
    assert.deepEqual(body.sections.passwordReset, { available: false });
    assert.equal(body.sections.shuttle.counts.bookings, 2);
    const message = calls.find((call) => call.sql.includes('MessageActivities'));
    assert.deepEqual(message.params, [Date.parse('2026-12-24T00:00:00Z'), Date.parse('2026-12-31T00:00:00Z')]);
    assert.deepEqual(calls.find((call) => call.sql.includes('AnalyticsClientActivity')).params, ['2026-12-24', '2026-12-31']);
    assert.deepEqual(calls.find((call) => call.sql.includes('AS operationsOrders')).params,
        ['פעיל активный', 'ביטול נסיעה отмена поезд', '2026-12-24 00:00:00', '2026-12-31 00:00:00']);
    assert.deepEqual(calls.find((call) => call.sql.includes('AS operationsBacklogPending')).params, []);
});

test('worker Redis snapshots require an authorized audited request', async (t) => {
    let reads = 0;
    const { request, calls } = await setup(t, {
        workerRedisSnapshot: async () => {
            reads++;
            return { workerStream: { available: true, counts: { streamLag: 5 } }, fcmQueue: { available: false } };
        }
    });
    assert.equal((await request('/breakdowns', '0500000000')).status, 403);
    assert.equal(reads, 0);
    const response = await request('/breakdowns', '0546799693');
    assert.equal((await response.json()).sections.workerStream.counts.streamLag, 5);
    assert.equal(reads, 1);
    assert.equal(calls.filter((call) => call.sql.includes('AnalyticsDashboardAudit')).length, 2);
});

test('configured helpdesk SLA uses explicit policy and selected cohort', async (t) => {
    const { request, calls } = await setup(t, {
        helpdeskSlaPolicy: { targetMinutes: 480, riskMinutes: 60 }
    });
    const response = await request('/breakdowns?range=today', '0546799693');
    const { sections } = await response.json();
    assert.deepEqual(sections.helpdeskSla.counts, {
        openTickets: 3, atRisk: 1, overdue: 1, slaTargetMinutes: 480, slaRiskWindowMinutes: 60
    });
    assert.deepEqual(calls.find((call) => call.sql.includes('AS atRisk')).params,
        [420, 480, 480, '2026-12-30 00:00:00', '2026-12-31 00:00:00']);
});

test('platform and helpdesk department filters affect only attributable metrics and are audited', async (t) => {
    const { request, calls } = await setup(t, {
        helpdeskSlaPolicy: { targetMinutes: 480, riskMinutes: 60 }
    });
    const department = "IT' OR 1=1 --";
    const response = await request(`/breakdowns?range=7d&platform=ios&department=${encodeURIComponent(department)}`, '0546799693');
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.filters.platform, 'ios');
    assert.equal(body.filters.department, department);
    assert.equal(JSON.parse(calls[0].params[3]).department, department);
    const clients = calls.filter((call) => call.sql.includes('FROM `AnalyticsClientActivity`'));
    assert.equal(clients.length, 2);
    for (const call of clients) {
        assert.match(call.sql, /`Platform` = \?/);
        assert.equal(call.params.at(-1), 'ios');
    }
    const helpdesk = calls.filter((call) => call.sql.includes('t.`department` = ?'));
    assert.equal(helpdesk.length, 4);
    for (const call of helpdesk) {
        assert.equal(call.params.at(-1), department);
        assert.equal(call.sql.includes(department), false);
    }
    const messages = calls.find((call) => call.sql.includes('FROM `MessageActivities`'));
    assert.equal(messages.params.length, 2);
    assert.equal((await request('/breakdowns?platform=unknown', '0546799693')).status, 400);
    assert.equal((await request('/breakdowns?department=%0A', '0546799693')).status, 400);
});

test('HTTP error feed enforces authorization, filters and auditing', async (t) => {
    const { request, calls } = await setup(t);
    assert.equal((await request('/http-errors?range=today', '0500000000')).status, 403);
    assert.equal(calls.filter((call) => call.sql.includes('FROM `AnalyticsHttpErrors`')).length, 0);
    const response = await request('/http-errors?range=today', '0546799693');
    assert.equal(response.status, 200);
    assert.equal((await response.json()).rows[0].CorrelationId, 'test-id');
    assert.equal(calls.filter((call) => call.sql.includes('AnalyticsDashboardAudit')).length, 2);
    assert.deepEqual(calls.at(-1).params, ['2026-12-30 00:00:00', '2026-12-31 00:00:00']);
});

test('undefined ratios and latencies are not represented as zero', async (t) => {
    const { request } = await setup(t, { noSamples: true });
    const response = await request('/breakdowns?range=today', '0546799693');
    const { sections } = await response.json();
    assert.equal(sections.activity.counts.stickinessPercent, undefined);
    assert.equal(sections.messageReadLatency.counts.readLatencySamples, 0);
    assert.equal(sections.messageReadLatency.counts.medianReadLatencyMs, undefined);
    assert.equal(sections.uploadScans.counts.scanPassPercent, undefined);
});

test('worker heartbeat snapshot requires an authorized audited request', async (t) => {
    const { request, calls } = await setup(t);
    assert.equal((await request('/worker-heartbeats', '0500000000')).status, 403);
    assert.equal((await request('/worker-heartbeats?range=today', '0546799693')).status, 400);
    const response = await request('/worker-heartbeats', '0546799693');
    assert.equal(response.status, 200);
    assert.equal((await response.json()).rows[0].fresh, 1);
    assert.equal(calls.filter((call) => call.sql.includes('AnalyticsDashboardAudit')).length, 3);
});

test('message heatmap uses UTC weekday/hour buckets, filters the cohort and audits access', async (t) => {
    const { request, calls } = await setup(t);
    assert.equal((await request('/message-heatmap?range=7d', '0500000000')).status, 403);
    const response = await request('/message-heatmap?range=7d', '0546799693');
    assert.equal(response.status, 200);
    const body = await response.json();
    assert.equal(body.timezone, 'UTC');
    assert.equal(body.cells.length, 168);
    assert.deepEqual(body.cells[58], { weekday: 2, hour: 10, sent: 4 });
    assert.deepEqual(body.cells[0], { weekday: 0, hour: 0, sent: 0 });
    assert.equal(calls.filter((call) => call.sql.includes('INSERT INTO `AnalyticsDashboardAudit`')).length, 2);
    const query = calls.find((call) => call.sql.includes('GROUP BY weekday, hour'));
    assert.deepEqual(query.params, [Date.parse('2026-12-24T00:00:00Z'), Date.parse('2026-12-31T00:00:00Z')]);
});

test('AD error groups and latency samples do not invent an average without timings', async (t) => {
    const { request } = await setup(t, {
        passwordRows: {
            summary: { requested: 2, adSuccess: 1, adLatencySamples: 0, avgAdLatencySeconds: null, pendingPastExpiry: 1 },
            errors: [{ groupKey: '0x80070005', groupCount: 1 }]
        }
    });
    const body = await (await request('/breakdowns?range=7d', '0546799693')).json();
    assert.deepEqual(body.sections.passwordReset.counts, { requested: 2, adSuccess: 1, adLatencySamples: 0, pendingPastExpiry: 1 });
    assert.deepEqual(body.sections.resetErrors.counts, { '0x80070005': 1 });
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
    const recorded = [];
    let status = { status: 'success', isRestricted: false };
    app.use((req, _res, next) => {
        req.authUser = req.get('x-user');
        next();
    });
    registerAuthController(app, {
        normalizeUserCandidate: (value) => String(value || '').trim(),
        requireAuthorizedUser: () => (_req, _res, next) => next(),
        mysqlLogsService: { checkAuth: async () => status },
        recordAnalyticsActivity: async (...args) => recorded.push(args),
        isAnalyticsAdmin: createAnalyticsAdminChecker('0505203520')
    });
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve) => server.close(resolve)));
    const capability = async (user) => {
        const response = await fetch(`http://127.0.0.1:${server.address().port}/auth/session?clientPlatform=web`, {
            headers: { 'x-user': user }
        });
        return (await response.json()).canViewAnalytics;
    };
    assert.equal(await capability('0505203520'), true);
    assert.deepEqual(recorded[0], ['0505203520', 'activity', 'web', null]);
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
