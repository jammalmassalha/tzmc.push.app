'use strict';

function createAnalyticsAdminChecker(configuredIds) {
    const ids = configuredIds === undefined
        ? ['0546799693', '0505203520']
        : configuredIds.split(',').map((id) => id.trim()).filter(Boolean);
    const allowlist = new Set(ids);
    return (user) => allowlist.has(String(user || '').trim());
}

module.exports = { createAnalyticsAdminChecker };
