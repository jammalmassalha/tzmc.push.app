'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createAnalyticsPushRecorder } = require('../services/analytics-push');

test('push attempt counters persist accepted, failed and FCM pruning without payloads', async () => {
    const calls = [];
    const recorder = createAnalyticsPushRecorder({
        pool: { execute: async (_sql, params) => calls.push(params) }
    });
    await recorder.record('fcm', { accepted: 2, failed: 1, pruned: 1 });
    await recorder.record('webpush', { accepted: 1, failed: 3 });
    await recorder.record('fcm', { accepted: 0, failed: 0 });
    assert.deepEqual(calls, [['fcm', 2, 1, 1], ['webpush', 1, 3, 0]]);
    await assert.rejects(recorder.record('other', { accepted: 1, failed: 0 }), /Invalid/);
    await assert.rejects(recorder.record('fcm', { accepted: -1, failed: 0 }), /Invalid/);
});
