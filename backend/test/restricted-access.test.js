const assert = require('node:assert/strict');
const test = require('node:test');
const { createRestrictedAccess } = require('../services/restricted-access');

const OUTSIDER = '0501111111';
const EMPLOYEE = '0502222222';
const SECRETARY = '0503333333';

function setup({ fail = false } = {}) {
    return createRestrictedAccess({
        mysqlLogsService: {
            async findRestrictedUsers(users) {
                if (fail) throw new Error('db down');
                return new Set(users.filter((user) => user === OUTSIDER));
            },
            async listActiveSecretaries() {
                return [{ PhoneNumber: '050-333-3333', DepartName: 'HR' }];
            }
        }
    });
}

async function runGate(access, { method = 'GET', path, body, user = OUTSIDER }) {
    const result = { passed: false, status: 200, body: undefined };
    const res = {
        status(code) { result.status = code; return this; },
        json(payload) { result.body = payload; return this; }
    };
    await access.gate({ authUser: user, method, path, body }, res, () => { result.passed = true; });
    return { ...result, res, result };
}

test('restricted users are denied every module that is not allow-listed', async () => {
    const access = setup();
    for (const [method, path] of [
        ['GET', '/notify/shuttle/stations'],
        ['POST', '/helpdesk/tickets'],
        ['POST', '/Notify'],
        ['POST', '/notify/group-update/'],
        ['POST', '/delete'],
        ['GET', '/notify/employees-data']
    ]) {
        const outcome = await runGate(access, { method, path });
        assert.equal(outcome.status, 403, path);
        assert.equal(outcome.passed, false, path);
    }
    assert.equal((await runGate(access, { path: '/notify/main.dart.js' })).passed, true);
    assert.equal((await runGate(access, { path: '/helpdesk/locations', user: EMPLOYEE })).passed, true);
    assert.deepEqual((await runGate(access, { path: '/notify/groups' })).body, { groups: [] });
});

test('restricted users may only address one active secretary', async () => {
    const access = setup();
    assert.equal(await access.resolveReplySecretary(EMPLOYEE, { originalSender: OUTSIDER }), null);
    const secretary = await access.resolveReplySecretary(OUTSIDER, { originalSender: SECRETARY });
    assert.equal(secretary.DepartName, 'HR');
    for (const payload of [
        { originalSender: EMPLOYEE },
        { originalSender: SECRETARY, membersToNotify: [EMPLOYEE] },
        { originalSender: SECRETARY, groupId: 'group:1' },
        {}
    ]) {
        await assert.rejects(access.resolveReplySecretary(OUTSIDER, payload), { status: 403 });
    }
    const typing = await runGate(access, { method: 'POST', path: '/typing', body: { targetUser: EMPLOYEE } });
    assert.equal(typing.status, 403);
});

test('only secretaries and the user themselves can deliver to a restricted user', async () => {
    const access = setup();
    assert.deepEqual(await access.filterDeliverable([OUTSIDER, EMPLOYEE], EMPLOYEE), [EMPLOYEE]);
    assert.deepEqual(await access.filterDeliverable([OUTSIDER], 'group:1'), []);
    assert.deepEqual(await access.filterDeliverable([OUTSIDER], SECRETARY), [OUTSIDER]);
    assert.deepEqual(await access.filterDeliverable([OUTSIDER], OUTSIDER), [OUTSIDER]);
});

test('history responses only keep direct secretary conversations', async () => {
    const outcome = await runGate(setup(), { path: '/notify/messages/logs' });
    outcome.res.json({
        messages: [
            { messageId: 'in', sender: SECRETARY },
            { messageId: 'out', sender: OUTSIDER, toUser: SECRETARY },
            { messageId: 'other', sender: EMPLOYEE, toUser: OUTSIDER },
            { messageId: 'group', sender: SECRETARY, groupId: 'group:1' }
        ],
        chats: [{ chatId: SECRETARY }, { chatId: EMPLOYEE }]
    });
    assert.deepEqual(outcome.result.body.messages.map((message) => message.messageId), ['in', 'out']);
    assert.deepEqual(outcome.result.body.chats, [{ chatId: SECRETARY }]);
});

test('access checks fail closed when the database is unavailable', async () => {
    const outcome = await runGate(setup({ fail: true }), { path: '/messages' });
    assert.equal(outcome.status, 503);
    assert.equal(outcome.passed, false);
});

test('a failing Secretaries lookup keeps outsiders restricted but lets them sign in', async () => {
    const { MysqlLogsService } = require('../dist/services/mysql-logs.service');
    const service = Object.create(MysqlLogsService.prototype);
    service.ensureSubscribeTable = async () => {};
    service.ensureSecretariesTable = async () => {};
    service.pool = {
        async query(sql) {
            if (sql.includes('`Secretaries`')) throw new Error('no such table');
            return [[{ User: OUTSIDER, FullName: '', Staus: '0', ExeptionStatus: '0' }]];
        }
    };
    const result = await service.checkAuth(OUTSIDER);
    assert.equal(result.status, 'success');
    assert.equal(result.isRestricted, true);
});

test('numeric Staus and ExeptionStatus columns are read correctly', async () => {
    const { MysqlLogsService } = require('../dist/services/mysql-logs.service');
    const service = Object.create(MysqlLogsService.prototype);
    service.ensureSubscribeTable = async () => {};
    service.ensureSecretariesTable = async () => {};
    let row;
    service.pool = {
        async query(sql) {
            return [sql.includes('`Secretaries`') ? [] : [row]];
        }
    };
    row = { User: OUTSIDER, Staus: 0, ExeptionStatus: 0 };
    assert.equal((await service.checkAuth(OUTSIDER)).isRestricted, true);
    row = { User: OUTSIDER, Staus: 1, ExeptionStatus: 0 };
    const approved = await service.checkAuth(OUTSIDER);
    assert.equal(approved.status, 'success');
    assert.equal(approved.isRestricted, undefined);
});
