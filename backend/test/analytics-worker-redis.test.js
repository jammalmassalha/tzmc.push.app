'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { readWorkerRedis } = require('../services/analytics-worker-redis');

function fakeRedis({ groups, values, streamError, queueError }) {
    const calls = [];
    const transaction = {};
    for (const command of ['exists', 'llen', 'lindex', 'zcard']) {
        transaction[command] = (...args) => { calls.push([command, ...args]); return transaction; };
    }
    transaction.exec = async () => {
        if (queueError) throw new Error('queue offline');
        return values.map((value) => [null, value]);
    };
    return {
        calls,
        xinfo: async (...args) => {
            calls.push(['xinfo', ...args]);
            if (streamError) throw new Error('stream missing');
            return groups;
        },
        multi: () => transaction
    };
}

test('reads stream group and BullMQ counts without exposing payloads', async () => {
    const redis = fakeRedis({
        groups: [
            ['name', 'another-group', 'consumers', 1, 'pending', 0, 'lag', 0],
            ['name', 'websocket-group', 'pending', 4, 'lag', 7, 'consumers', 2]
        ],
        values: [1, 4, '0:marker', 1, null, 2, 5, 6, 3]
    });
    const result = await readWorkerRedis(redis);
    assert.deepEqual(result.workerStream.counts, { streamConsumers: 2, streamPending: 4, streamLag: 7 });
    assert.deepEqual(result.fcmQueue.counts, {
        fcmQueueWaiting: 3, fcmQueuePaused: 1, fcmQueueActive: 2,
        fcmQueueDelayed: 5, fcmQueueFailed: 6, fcmQueuePrioritized: 3
    });
    assert.deepEqual(redis.calls[0], ['xinfo', 'GROUPS', 'message-events']);
    assert.equal(redis.calls.some(([command]) => ['xrange', 'get', 'hgetall'].includes(command)), false);
});

test('missing or invalid data is unavailable and unknown lag is omitted', async () => {
    const logger = { error() {} };
    let redis = fakeRedis({
        groups: [['name', 'websocket-group', 'consumers', 1, 'pending', 0, 'lag', null]],
        values: [0, 0, null, 0, null, 0, 0, 0, 0]
    });
    let result = await readWorkerRedis(redis, logger);
    assert.deepEqual(result.workerStream.counts, { streamConsumers: 1, streamPending: 0 });
    assert.deepEqual(result.fcmQueue, { available: false });
    redis = fakeRedis({ groups: [['name', 'websocket-group', 'pending', -1, 'consumers', 1]], queueError: true });
    result = await readWorkerRedis(redis, logger);
    assert.deepEqual(result, { workerStream: { available: false }, fcmQueue: { available: false } });
    redis = fakeRedis({ streamError: true, values: [1, 0, null, 0, null, 0, 0, 0, 0] });
    result = await readWorkerRedis(redis, logger);
    assert.equal(result.workerStream.available, false);
    assert.equal(result.fcmQueue.counts.fcmQueueDelayed, 0);
});
