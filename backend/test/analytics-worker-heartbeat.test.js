'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { startWorkerHeartbeat } = require('../services/analytics-worker-heartbeat');

test('heartbeats identify a worker instance without overlapping slow writes', async () => {
    const calls = [];
    let release;
    const pending = new Promise((resolve) => { release = resolve; });
    const stop = startWorkerHeartbeat({
        pool: { execute: async (_sql, params) => { calls.push(params); await pending; } },
        kind: 'fcm',
        intervalMs: 5
    });
    await new Promise((resolve) => setTimeout(resolve, 25));
    assert.equal(calls.length, 1);
    release();
    await new Promise((resolve) => setTimeout(resolve, 25));
    stop();
    assert.ok(calls.length >= 2);
    assert.match(calls[0][0], /^[0-9a-f-]{36}$/);
    assert.equal(calls[0][1], 'fcm');
    assert.equal(calls[1][0], calls[0][0]);
    assert.throws(() => startWorkerHeartbeat({ pool: {}, kind: 'invalid' }), /Invalid/);
});
