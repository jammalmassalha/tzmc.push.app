'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { createUploadScanRecorder, instrumentUploadValidation } = require('../services/analytics-upload-scans');

test('upload reporting preserves validation results and exceptions', async () => {
    const calls = [];
    const recorder = { record: (outcome, size) => calls.push([outcome, size]) };
    const validate = instrumentUploadValidation(async (file) => {
        if (file.fail) throw new Error('scan failed');
        return { ok: file.safe, message: '' };
    }, recorder);
    assert.equal((await validate({ safe: true, size: 12 })).ok, true);
    assert.equal((await validate({ safe: false, size: 20 })).ok, false);
    await assert.rejects(validate({ fail: true, size: 4 }), /scan failed/);
    assert.deepEqual(calls, [['passed', 12], ['rejected', 20], ['error', 4]]);
    const unavailable = instrumentUploadValidation(async () => ({ ok: true }), {
        record: () => { throw new Error('telemetry failure'); }
    }, { error() {} });
    assert.equal((await unavailable({ size: 1 })).ok, true);
});

test('upload scans batch known sizes and retry failed writes', async () => {
    let fail = true;
    const calls = [];
    const recorder = createUploadScanRecorder({
        pool: { execute: async (_sql, params) => {
            calls.push(params);
            if (fail) throw new Error('offline');
        } },
        now: () => new Date('2026-12-30T12:34:56Z'),
        logger: { error() {} }
    });
    recorder.record('passed', 10);
    recorder.record('passed', undefined);
    recorder.record('rejected', 20);
    await recorder.flush();
    fail = false;
    await recorder.flush();
    assert.deepEqual(calls[1], [
        '2026-12-30 12:00:00', 'passed', 2, 1, 10,
        '2026-12-30 12:00:00', 'rejected', 1, 1, 20
    ]);
    assert.throws(() => recorder.record('unknown', 1), /Invalid/);
});
