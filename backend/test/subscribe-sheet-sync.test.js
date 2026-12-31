'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { syncSubscribeSheet } = require('../services/subscribe-sheet-sync');

function setup(pages, sync = async () => {}) {
    const offsets = [];
    return {
        offsets,
        options: {
            sheetService: {
                buildGoogleSheetGetUrl({ offset }) {
                    offsets.push(offset);
                    return `https://example.test/?offset=${offset}`;
                }
            },
            mysqlLogsService: { syncSubscribeRows: sync },
            fetchWithRetry: async () => {
                const page = pages.shift();
                return { ok: true, json: async () => page };
            }
        }
    };
}

test('sync reads all sheet pages, including rows beyond 10000', async () => {
    const written = [];
    const first = Array.from({ length: 10000 }, (_, i) => ({ user: String(i) }));
    const second = [{ user: '0533444727' }];
    const { offsets, options } = setup([
        { result: 'success', rows: first, nextOffset: 10000, hasMore: true },
        { result: 'success', rows: second, nextOffset: 10001, hasMore: false }
    ], async (rows) => written.push(rows));
    assert.equal(await syncSubscribeSheet(options), 10001);
    assert.deepEqual(offsets, [0, 10000]);
    assert.deepEqual(written, [first, second]);
});

test('sheet and database failures propagate instead of reporting success', async () => {
    const page = { result: 'success', rows: [{ user: '1' }], nextOffset: 1, hasMore: false };
    const database = setup([page], async () => { throw new Error('database unavailable'); });
    await assert.rejects(syncSubscribeSheet(database.options), /database unavailable/);
    const sheet = setup([{ result: 'error', message: 'sheet unavailable' }]);
    await assert.rejects(syncSubscribeSheet(sheet.options), /sheet unavailable/);
    const invalid = setup([{ ...page, nextOffset: 0, hasMore: true }]);
    await assert.rejects(syncSubscribeSheet(invalid.options), /pagination/);
});
