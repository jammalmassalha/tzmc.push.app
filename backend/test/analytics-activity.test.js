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

    test('platform reporting is per user and platform and rejects invalid values', async () => {
        const calls = [];
        const recorder = createAnalyticsActivityRecorder({
            pool: { execute: async (sql, params) => calls.push({ sql, params }) },
            now: () => Date.parse('2026-12-30T12:00:00Z')
        });
        await recorder.record('0500000000', 'activity', 'android', '1.0.1');
        await recorder.record('0500000000', 'activity', 'android', '1.0.2');
        await recorder.record('0500000000', 'activity', 'web');
        await assert.rejects(recorder.record('0500000000', 'activity', 'spoofed'), /Invalid client platform/);
        await assert.rejects(recorder.record('0500000000', 'activity', 'web', 'not-a-version'), /Invalid client version/);
        const platformWrites = calls.filter((call) => call.sql.includes('AnalyticsClientActivity'));
        assert.deepEqual(platformWrites.map((call) => call.params), [
            ['0500000000', 'android', '1.0.1'], ['0500000000', 'web', '']
        ]);
    });

    test('platform write failures are retried instead of being throttled', async () => {
        let attempts = 0;
        const recorder = createAnalyticsActivityRecorder({
            pool: { execute: async (sql) => {
                if (sql.includes('AnalyticsClientActivity') && ++attempts === 1) throw new Error('unavailable');
            } },
            now: () => 1000000
        });
        await assert.rejects(recorder.record('0500000000', 'activity', 'ios'), /unavailable/);
        await recorder.record('0500000000', 'activity', 'ios');
        assert.equal(attempts, 2);
    });
    await assert.rejects(recorder.record('0500000000'), /unavailable/);
    await recorder.record('0500000000');
    assert.equal(attempts, 2);
});
