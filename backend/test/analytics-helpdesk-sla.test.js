'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { parseHelpdeskSlaPolicy } = require('../services/analytics-helpdesk-sla');

test('helpdesk SLA requires an explicit valid target and risk window', () => {
    assert.equal(parseHelpdeskSlaPolicy(undefined, undefined), null);
    assert.deepEqual(parseHelpdeskSlaPolicy('480', '60'), { targetMinutes: 480, riskMinutes: 60 });
    for (const [target, risk] of [['480', ''], ['0', '1'], ['30', '31'], ['1.5', '1'], ['525601', '1']]) {
        assert.throws(() => parseHelpdeskSlaPolicy(target, risk), /SLA/);
    }
});
