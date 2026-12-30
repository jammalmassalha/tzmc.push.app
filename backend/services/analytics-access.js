'use strict';

function createAnalyticsAdminChecker(configuredIds) {
    const ids = configuredIds === undefined
        ? ['0546799693', '0505203520']
        : configuredIds.split(',').map((id) => id.trim()).filter(Boolean);
    const allowlist = new Set(ids);
    return (user) => allowlist.has(String(user || '').trim());
}

function createAnalyticsRestrictionChecker(mysqlLogsService) {
    return async (user) => {
        const result = await mysqlLogsService.checkAuth(user);
        if (!result || result.status !== 'success' || result.isActive !== true) {
            throw new Error('Subscriber status unavailable or inactive');
        }
        return result.isRestricted === true;
    };
}

module.exports = { createAnalyticsAdminChecker, createAnalyticsRestrictionChecker };
