const test = require('node:test');
const assert = require('node:assert/strict');

const {
  DEFAULT_SHUTTLE_SHIFT_OPTIONS,
  normalizeShuttleShiftOptions
} = require('../services/shuttle-shift-options.service');

test('default shuttle shift options retain the current booking times and order', () => {
  assert.deepEqual(DEFAULT_SHUTTLE_SHIFT_OPTIONS, ['05:00', '06:00', '12:00', '14:00', '22:00']);
});

test('normalizes valid shuttle times while preserving admin-defined order', () => {
  assert.deepEqual(
    normalizeShuttleShiftOptions(['22:00', '05:30', '12:00']),
    ['22:00', '05:30', '12:00']
  );
});

test('rejects empty, invalid, duplicate, and oversized shuttle time lists', () => {
  assert.throws(() => normalizeShuttleShiftOptions([]), /between 1 and 30/);
  assert.throws(() => normalizeShuttleShiftOptions(['5:00']), /Invalid shuttle time/);
  assert.throws(() => normalizeShuttleShiftOptions(['05:00', '05:00']), /Duplicate shuttle time/);
  assert.throws(
    () => normalizeShuttleShiftOptions(Array.from({ length: 31 }, () => '05:00')),
    /between 1 and 30/
  );
});
