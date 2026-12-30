'use strict';

const crypto = require('crypto');

function startWorkerHeartbeat({ pool, kind, intervalMs = 30000, logger = console }) {
    if (!['fcm', 'websocket-fanout'].includes(kind)) throw new Error('Invalid worker kind');
    const instanceId = crypto.randomUUID();
    let writing = false;
    const beat = async () => {
        if (writing) return;
        writing = true;
        try {
            await pool.execute(
                `INSERT INTO \`AnalyticsWorkerHeartbeats\` (\`InstanceId\`, \`WorkerKind\`, \`LastSeenAt\`)
                 VALUES (?, ?, UTC_TIMESTAMP())
                 ON DUPLICATE KEY UPDATE \`LastSeenAt\` = VALUES(\`LastSeenAt\`)`,
                [instanceId, kind]
            );
        } catch (error) {
            logger.error('[ANALYTICS] Worker heartbeat failed:', error.message);
        } finally {
            writing = false;
        }
    };
    void beat();
    const timer = setInterval(() => { void beat(); }, intervalMs);
    timer.unref();
    return () => clearInterval(timer);
}

module.exports = { startWorkerHeartbeat };
