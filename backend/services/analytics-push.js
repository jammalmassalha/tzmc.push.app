'use strict';

function createAnalyticsPushRecorder({ pool }) {
    async function record(channel, counts) {
        const { accepted, failed, pruned = 0 } = counts || {};
        if (!['fcm', 'webpush'].includes(channel) ||
            ![accepted, failed, pruned].every((value) => Number.isSafeInteger(value) && value >= 0)) {
            throw new Error('Invalid push analytics');
        }
        if (accepted === 0 && failed === 0 && pruned === 0) return;
        await pool.execute(
            `INSERT INTO \`AnalyticsPushAttempts\` (\`HourUtc\`, \`Channel\`, \`Accepted\`, \`Failed\`, \`Pruned\`)
             VALUES (DATE_FORMAT(UTC_TIMESTAMP(), '%Y-%m-%d %H:00:00'), ?, ?, ?, ?)
             ON DUPLICATE KEY UPDATE \`Accepted\` = \`Accepted\` + VALUES(\`Accepted\`),
               \`Failed\` = \`Failed\` + VALUES(\`Failed\`), \`Pruned\` = \`Pruned\` + VALUES(\`Pruned\`)`,
            [channel, accepted, failed, pruned]
        );
    }

    return { record };
}

module.exports = { createAnalyticsPushRecorder };
