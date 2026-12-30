'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createAnalyticsActivityRecorder } = require('../services/analytics-activity');

test('activity is throttled, login methods are counted, and a new UTC day is recorded', async () => {
    let time = Date.parse('2026-12-30T23:59:00Z');
    const calls = [];
    const recorder = createAnalyticsActivityRecorder({
        pool: { execute: async (_sql, params) => calls.push(params) },
        now: () => time
    });
    await recorder.record('0500000000');
    await recorder.record('0500000000');
    await recorder.record('0500000000', 'sms');
    await recorder.record('0500000000', 'windows');
    time += 120000;
    await recorder.record('0500000000');
    assert.deepEqual(calls, [
        ['0500000000', 0, 0],
        ['0500000000', 1, 0],
        ['0500000000', 0, 1],
        ['0500000000', 0, 0]
    ]);
});

test('a failed write does not suppress the next activity retry', async () => {
    let attempts = 0;
    const recorder = createAnalyticsActivityRecorder({
        pool: { execute: async () => { if (++attempts === 1) throw new Error('unavailable'); } },
        now: () => 1000000
    });
    await assert.rejects(recorder.record('0500000000'), /unavailable/);
    await recorder.record('0500000000');
    assert.equal(attempts, 2);
});
