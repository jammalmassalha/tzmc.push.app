'use strict';

const Redis = require('ioredis');

const unavailable = () => ({ available: false });

function count(value) {
    const number = Number(value);
    if (value === null || value === undefined || !Number.isSafeInteger(number) || number < 0) {
        throw new Error('Invalid Redis count');
    }
    return number;
}

async function readStream(client) {
    const groups = await client.xinfo('GROUPS', 'message-events');
    if (!Array.isArray(groups)) throw new Error('Invalid stream group response');
    const group = groups.map((fields) => {
        if (!Array.isArray(fields) || fields.length % 2 !== 0) throw new Error('Invalid stream group');
        return Object.fromEntries(Array.from({ length: fields.length / 2 }, (_, index) =>
            [fields[index * 2], fields[index * 2 + 1]]));
    }).find((entry) => entry.name === 'websocket-group');
    if (!group) return unavailable();
    const counts = { streamConsumers: count(group.consumers), streamPending: count(group.pending) };
    if (group.lag !== null && group.lag !== undefined) counts.streamLag = count(group.lag);
    return { available: true, counts };
}

async function readQueue(client) {
    const prefix = 'bull:fcm-notifications:';
    const result = await client.multi()
        .exists(`${prefix}meta`)
        .llen(`${prefix}wait`).lindex(`${prefix}wait`, -1)
        .llen(`${prefix}paused`).lindex(`${prefix}paused`, -1)
        .llen(`${prefix}active`)
        .zcard(`${prefix}delayed`).zcard(`${prefix}failed`).zcard(`${prefix}prioritized`)
        .exec();
    if (!Array.isArray(result) || result.length !== 9) throw new Error('Invalid queue response');
    const values = result.map(([error, value]) => {
        if (error) throw error;
        return value;
    });
    if (!count(values[0])) return unavailable();
    const withoutMarker = (value, last) =>
        Math.max(0, count(value) - (typeof last === 'string' && last.startsWith('0:') ? 1 : 0));
    return { available: true, counts: {
        fcmQueueWaiting: withoutMarker(values[1], values[2]),
        fcmQueuePaused: withoutMarker(values[3], values[4]),
        fcmQueueActive: count(values[5]),
        fcmQueueDelayed: count(values[6]),
        fcmQueueFailed: count(values[7]),
        fcmQueuePrioritized: count(values[8])
    } };
}

async function readWorkerRedis(client, logger = console) {
    const [stream, queue] = await Promise.allSettled([readStream(client), readQueue(client)]);
    const section = (result, name) => {
        if (result.status === 'fulfilled') return result.value;
        logger.error(`[ANALYTICS] ${name} snapshot failed:`, result.reason?.message || 'Unknown error');
        return unavailable();
    };
    return { workerStream: section(stream, 'Redis stream'), fcmQueue: section(queue, 'FCM queue') };
}

function createWorkerRedisSnapshot(url, logger = console) {
    if (!url) return null;
    const client = new Redis(url, {
        lazyConnect: true,
        connectTimeout: 2000,
        commandTimeout: 2000,
        enableOfflineQueue: false,
        maxRetriesPerRequest: 1,
        retryStrategy: () => null
    });
    client.on('error', (error) => logger.error('[ANALYTICS] Worker Redis error:', error.message));
    let connecting;
    return async () => {
        try {
            if (client.status !== 'ready') {
                if (!connecting && ['wait', 'end'].includes(client.status)) {
                    connecting = client.connect().finally(() => { connecting = null; });
                }
                if (connecting) await connecting;
                if (client.status !== 'ready') throw new Error('Worker Redis is not ready');
            }
            return await readWorkerRedis(client, logger);
        } catch (error) {
            logger.error('[ANALYTICS] Worker Redis unavailable:', error.message);
            return { workerStream: unavailable(), fcmQueue: unavailable() };
        }
    };
}

module.exports = { createWorkerRedisSnapshot, readWorkerRedis };
