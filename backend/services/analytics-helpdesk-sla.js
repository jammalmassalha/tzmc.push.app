'use strict';

function parseHelpdeskSlaPolicy(targetValue, riskValue) {
    if (!targetValue && !riskValue) return null;
    if (!/^[1-9]\d*$/.test(targetValue || '') || !/^[1-9]\d*$/.test(riskValue || '')) {
        throw new Error('Both helpdesk SLA settings must be positive whole minutes');
    }
    const targetMinutes = Number(targetValue);
    const riskMinutes = Number(riskValue);
    if (!Number.isSafeInteger(targetMinutes) || targetMinutes > 525600 || riskMinutes > targetMinutes) {
        throw new Error('Invalid helpdesk SLA target or risk window');
    }
    return { targetMinutes, riskMinutes };
}

module.exports = { parseHelpdeskSlaPolicy };
