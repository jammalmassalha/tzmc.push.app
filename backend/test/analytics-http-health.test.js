'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const { createHttpHealthRecorder, histogramCounts } = require('../services/analytics-http-health');

test('percentiles use histogram upper bounds and omit percentiles without samples', () => {
    assert.deepEqual(histogramCounts([]), { httpRequests: 0, httpRateLimited: 0, httpServerErrors: 0 });
    assert.deepEqual(histogramCounts([
        { UpperBoundMs: 0, Requests: 1, RateLimited: 0, ServerErrors: 1 },
        { UpperBoundMs: 100, Requests: 94, RateLimited: 2, ServerErrors: 0 },
        { UpperBoundMs: 500, Requests: 5, RateLimited: 1, ServerErrors: 0 }
    ]), {
        httpRequests: 100, httpRateLimited: 3, httpServerErrors: 1,
        httpP95UpperMs: 500, httpP99UpperMs: 500
    });
    assert.deepEqual(histogramCounts([
        { UpperBoundMs: 0, Requests: 1, RateLimited: 0, ServerErrors: 1 }
    ]), {
        httpRequests: 1, httpRateLimited: 0, httpServerErrors: 1,
        httpP95AtLeastMs: 10000, httpP99AtLeastMs: 10000
    });
});

test('HTTP health records finished responses, retries failed batches and does not expose URLs', async (t) => {
    const calls = [];
    let fail = true;
    let ticks = 0n;
    const recorder = createHttpHealthRecorder({
        pool: { execute: async (sql, params) => {
            calls.push({ sql, params });
            if (sql.includes('AnalyticsHttpLatency') && fail) throw new Error('offline');
        } },
        logger: { error() {} },
        now: () => new Date('2026-12-30T12:34:56Z'),
        clock: () => (ticks += 10_000_000n)
    });
    const app = express();
    app.use(recorder.middleware);
    app.get('/busy', (_req, res) => res.sendStatus(429));
    app.get('/error', (_req, res) => res.sendStatus(503));
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve) => server.close(resolve)));
    const base = `http://127.0.0.1:${server.address().port}`;
    const limited = await fetch(`${base}/busy?private=value`);
    const error = await fetch(`${base}/error?private=value`);
    assert.match(error.headers.get('x-correlation-id'), /^[0-9a-f-]{36}$/);
    assert.notEqual(error.headers.get('x-correlation-id'), limited.headers.get('x-correlation-id'));
    await recorder.flush();
    const errorInsert = calls.find((call) => call.sql.includes('AnalyticsHttpErrors'));
    assert.deepEqual(errorInsert.params, ['2026-12-30 12:34:56', error.headers.get('x-correlation-id'), 'GET', 503]);
    fail = false;
    await recorder.flush();
    const histogramWrites = calls.filter((call) => call.sql.includes('AnalyticsHttpLatency'));
    assert.equal(histogramWrites.length, 2);
    assert.deepEqual(histogramWrites[1].params, ['2026-12-30 12:34:00', 50, 2, 1, 1]);
});
