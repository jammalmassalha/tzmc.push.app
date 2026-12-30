'use strict';

const { createAnalyticsAdminChecker } = require('./analytics-access');

function createAnalyticsInvalidator({ clients, adminUserIds, isRestricted, resolveSocketUser, logger = console }) {
    const isAdmin = createAnalyticsAdminChecker(adminUserIds);
    let running = false;
    return async function invalidate() {
        if (running) return;
        running = true;
        try {
            for (const [user, sockets] of clients) {
                if (!isAdmin(user)) continue;
                let restricted;
                try {
                    restricted = await isRestricted(user);
                } catch (error) {
                    logger.error('[ANALYTICS] Realtime access check failed:', error.message);
                    continue;
                }
                if (restricted !== false) continue;
                for (const socket of sockets) {
                    try {
                        if (socket.connected && resolveSocketUser(socket) === user) {
                            socket.emit('analytics:invalidate');
                        }
                    } catch (error) {
                        logger.error('[ANALYTICS] Realtime session check failed:', error.message);
                    }
                }
            }
        } finally {
            running = false;
        }
    };
}

module.exports = { createAnalyticsInvalidator };
