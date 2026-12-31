'use strict';

const CLIENT_PLATFORMS = new Set(['android', 'ios', 'web', 'windows', 'macos', 'linux', 'fuchsia']);
const CLIENT_VERSION_PATTERN = /^\d{1,6}\.\d{1,6}\.\d{1,6}(?:-[a-zA-Z0-9.-]{1,19})?$/;

function createAnalyticsActivityRecorder({ pool, now = Date.now, intervalMs = 300000 }) {
    const lastRecorded = new Map();
    const pending = new Set();
    let lastPrune = 0;

    async function record(user, method = 'activity', platform = null, version = null) {
        const userId = String(user || '').trim();
        if (!userId || !['activity', 'sms', 'windows'].includes(method)) return;
        if (platform !== null && !CLIENT_PLATFORMS.has(platform)) throw new Error('Invalid client platform');
        if (version !== null && (typeof version !== 'string' || !CLIENT_VERSION_PATTERN.test(version))) {
            throw new Error('Invalid client version');
        }
        const time = now();
        const key = `${new Date(time).toISOString().slice(0, 10)}:${userId}:${platform || ''}`;
        if (time - lastPrune >= intervalMs) {
            for (const [key, seen] of lastRecorded) {
                if (time - seen >= intervalMs) lastRecorded.delete(key);
            }
            lastPrune = time;
        }
        if (method === 'activity' && (pending.has(key) || time - (lastRecorded.get(key) ?? -Infinity) < intervalMs)) return;
        if (method === 'activity') pending.add(key);
        try {
            await pool.execute(
                `INSERT INTO \`AnalyticsUserActivity\` (\`UserId\`, \`ActivityDate\`, \`LastSeenAt\`, \`SmsLogins\`, \`WindowsLogins\`)
                 VALUES (?, UTC_DATE(), UTC_TIMESTAMP(), ?, ?)
                 ON DUPLICATE KEY UPDATE \`LastSeenAt\` = UTC_TIMESTAMP(),
                   \`SmsLogins\` = \`SmsLogins\` + VALUES(\`SmsLogins\`),
                   \`WindowsLogins\` = \`WindowsLogins\` + VALUES(\`WindowsLogins\`)`,
                [userId, method === 'sms' ? 1 : 0, method === 'windows' ? 1 : 0]
            );
            if (method === 'activity' && platform) {
                await pool.execute(
                    `INSERT INTO \`AnalyticsClientActivity\` (\`ActivityDate\`, \`UserId\`, \`Platform\`, \`AppVersion\`, \`LastSeenAt\`)
                     VALUES (UTC_DATE(), ?, ?, ?, UTC_TIMESTAMP())
                     ON DUPLICATE KEY UPDATE \`LastSeenAt\` = UTC_TIMESTAMP()`,
                    [userId, platform, version || '']
                );
            }
            if (method === 'activity') lastRecorded.set(key, time);
        } finally {
            if (method === 'activity') pending.delete(key);
        }
    }

    return { record };
}

module.exports = { createAnalyticsActivityRecorder, CLIENT_PLATFORMS };
