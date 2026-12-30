'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createAnalyticsInvalidator } = require('../services/analytics-realtime');

test('realtime invalidation is limited to unrestricted admins with valid socket sessions', async () => {
    const sent = [];
    const socket = (user, connected = true) => ({
        user, connected, emit: (...args) => sent.push([user, ...args])
    });
    const admin = socket('0546799693');
    const expired = socket('expired');
    const disconnected = socket('0546799693', false);
    const restricted = socket('0505203520');
    const other = socket('0500000000');
    let restrictedState = true;
    const invalidate = createAnalyticsInvalidator({
        clients: new Map([
            ['0546799693', new Set([admin, expired, disconnected])],
            ['0505203520', new Set([restricted])],
            ['0500000000', new Set([other])]
        ]),
        isRestricted: async (user) => user === '0505203520' && restrictedState,
        resolveSocketUser: (entry) => entry.user,
        logger: { error() {} }
    });
    await invalidate();
    assert.deepEqual(sent, [['0546799693', 'analytics:invalidate']]);
    restrictedState = false;
    await invalidate();
    assert.deepEqual(sent.slice(1), [
        ['0546799693', 'analytics:invalidate'],
        ['0505203520', 'analytics:invalidate']
    ]);
});

test('realtime status lookup errors fail closed', async () => {
    let emitted = false;
    const invalidate = createAnalyticsInvalidator({
        clients: new Map([['0546799693', new Set([{ connected: true, emit: () => { emitted = true; } }])]]),
        isRestricted: async () => { throw new Error('offline'); },
        resolveSocketUser: () => '0546799693',
        logger: { error() {} }
    });
    await invalidate();
    assert.equal(emitted, false);
});
