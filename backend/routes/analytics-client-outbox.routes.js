'use strict';

const express = require('express');
const { rateLimit } = require('express-rate-limit');

function createAnalyticsClientOutboxRouter({ pool }) {
    const router = express.Router();
    router.post('/', rateLimit({ windowMs: 60000, max: 60 }), async (req, res) => {
        const user = String(req.authSession?.user || '').trim();
        if (!user) return res.status(401).json({ error: 'Authentication required' });
        const body = req.body && typeof req.body === 'object' && !Array.isArray(req.body) ? req.body : {};
        const { deviceId, pending, retrying } = body;
        if (typeof deviceId !== 'string' || !/^dev_\d{10,16}_[a-f0-9]{16}$/.test(deviceId) ||
            !Number.isSafeInteger(pending) || pending < 0 || pending > 10000000 ||
            !Number.isSafeInteger(retrying) || retrying < 0 || retrying > pending ||
            Object.keys(body).some((key) => !['deviceId', 'pending', 'retrying'].includes(key))) {
            return res.status(400).json({ error: 'Invalid outbox report' });
        }
        try {
            await pool.execute(
                `INSERT INTO \`AnalyticsClientOutbox\` (\`DeviceId\`, \`UserId\`, \`PendingCount\`, \`RetryCount\`, \`UpdatedAt\`)
                 VALUES (?, ?, ?, ?, UTC_TIMESTAMP())
                 ON DUPLICATE KEY UPDATE \`PendingCount\` = VALUES(\`PendingCount\`),
                    \`RetryCount\` = VALUES(\`RetryCount\`), \`UpdatedAt\` = UTC_TIMESTAMP()`,
                [deviceId, user, pending, retrying]
            );
            return res.status(202).json({ accepted: true });
        } catch (error) {
            console.error('[ANALYTICS] Client outbox report failed:', error.message);
            return res.status(503).json({ error: 'Telemetry unavailable' });
        }
    });
    return router;
}

module.exports = { createAnalyticsClientOutboxRouter };
