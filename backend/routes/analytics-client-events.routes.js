'use strict';

const express = require('express');
const { rateLimit } = require('express-rate-limit');

function createAnalyticsClientEventsRouter({ pool }) {
    const router = express.Router();
    router.post('/', rateLimit({ windowMs: 60000, max: 120 }), async (req, res) => {
        const user = String(req.authSession?.user || '').trim();
        if (!user) return res.status(401).json({ error: 'Authentication required' });
        const body = req.body && typeof req.body === 'object' && !Array.isArray(req.body) ? req.body : {};
        const { eventId, eventType } = body;
        if (typeof eventId !== 'string' || !/^[a-f0-9]{32}$/.test(eventId) ||
            !['barcode', 'ocr', 'pushOpen', 'pushForegroundReceived'].includes(eventType) || Object.keys(body).some((key) => !['eventId', 'eventType'].includes(key))) {
            return res.status(400).json({ error: 'Invalid event' });
        }
        try {
            await pool.execute(
                `INSERT INTO \`AnalyticsClientEvents\` (\`UserId\`, \`EventId\`, \`EventType\`, \`CreatedAt\`)
                 VALUES (?, ?, ?, UTC_TIMESTAMP())
                 ON DUPLICATE KEY UPDATE \`EventId\` = \`EventId\``,
                [user, eventId, eventType]
            );
            return res.status(202).json({ accepted: true });
        } catch (error) {
            console.error('[ANALYTICS] Client event write failed:', error.message);
            return res.status(503).json({ error: 'Telemetry unavailable' });
        }
    });
    return router;
}

module.exports = { createAnalyticsClientEventsRouter };
