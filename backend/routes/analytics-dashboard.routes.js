'use strict';

const express = require('express');

const DEFAULT_ADMINS = ['0546799693', '0505203520'];
const DAY_MS = 86400000;

function parseRange(query, now = new Date()) {
    if (Object.keys(query).some((key) => !['range', 'start', 'end'].includes(key)) ||
        (query.range !== undefined && typeof query.range !== 'string')) {
        throw new Error('Unsupported filter');
    }
    const range = typeof query.range === 'string' ? query.range : 'today';
    const today = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate());
    let start;
    let end;
    if (range === 'custom') {
        const parseDate = (value) => {
            if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return NaN;
            const parsed = Date.parse(`${value}T00:00:00Z`);
            return Number.isFinite(parsed) && new Date(parsed).toISOString().slice(0, 10) === value
                ? parsed : NaN;
        };
        start = parseDate(query.start);
        end = parseDate(query.end) + DAY_MS;
        if (!Number.isFinite(start) || !Number.isFinite(end) || end <= start || end - start > 366 * DAY_MS) {
            throw new Error('Invalid custom date range');
        }
    } else {
        const days = new Map([['today', 1], ['7d', 7], ['30d', 30]]).get(range);
        if (!days) throw new Error('Invalid range');
        end = today + DAY_MS;
        start = end - days * DAY_MS;
    }
    return { range, start: new Date(start).toISOString(), endExclusive: new Date(end).toISOString() };
}

function createAnalyticsDashboardRouter({ pool, adminUserIds, restrictedGate, now = () => new Date() }) {
    const ids = adminUserIds === undefined ? DEFAULT_ADMINS : adminUserIds.split(',').map((id) => id.trim()).filter(Boolean);
    const admins = new Set(ids);
    const router = express.Router();

    router.use(async (req, res, next) => {
        res.set('Cache-Control', 'no-store');
        const actor = String(req.authSession?.user || '').trim();
        const allowed = admins.has(actor);
        const filterValue = (value) => typeof value === 'string' ? value.slice(0, 40) : undefined;
        try {
            await pool.execute(
                'INSERT INTO `AnalyticsDashboardAudit` (`Actor`, `IpAddress`, `Route`, `Filters`, `Allowed`) VALUES (?, ?, ?, ?, ?)',
                [(actor || '(unauthenticated)').slice(0, 100), String(req.ip || '').slice(0, 64), req.path.slice(0, 100),
                    JSON.stringify({ range: filterValue(req.query.range), start: filterValue(req.query.start), end: filterValue(req.query.end) }), allowed]
            );
        } catch (error) {
            console.error('[ANALYTICS] Audit write failed:', error.message);
            return res.status(allowed ? 503 : actor ? 403 : 401).json({ error: allowed ? 'Audit unavailable' : actor ? 'Forbidden' : 'Authentication required' });
        }
        if (!actor) return res.status(401).json({ error: 'Authentication required' });
        if (!allowed) return res.status(403).json({ error: 'Forbidden' });
        return next();
    });

    if (restrictedGate) router.use(restrictedGate);

    router.get('/summary', async (req, res) => {
        let filters;
        try {
            filters = parseRange(req.query, now());
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        try {
            const [rows] = await pool.execute(
                `SELECT COUNT(*) AS total,
                    COALESCE(SUM(TRIM(COALESCE(\`Staus\`, '')) = '1' OR TRIM(COALESCE(\`ExeptionStatus\`, '')) = '1'), 0) AS approved,
                    COALESCE(SUM(TRIM(COALESCE(\`Staus\`, '')) = '0' AND TRIM(COALESCE(\`ExeptionStatus\`, '')) IN ('', '0')), 0) AS statusZero,
                    COALESCE(SUM(\`DateTimeRegistration\` >= ? AND \`DateTimeRegistration\` < ?), 0) AS registered
                 FROM \`Subscribe\``,
                [filters.start.slice(0, 19).replace('T', ' '), filters.endExclusive.slice(0, 19).replace('T', ' ')]
            );
            const row = rows[0];
            return res.json({
                filters,
                users: {
                    total: Number(row.total),
                    approved: Number(row.approved),
                    statusZero: Number(row.statusZero),
                    registered: Number(row.registered)
                }
            });
        } catch (error) {
            console.error('[ANALYTICS] Summary query failed:', error.message);
            return res.status(503).json({ error: 'Analytics unavailable' });
        }
    });

    return router;
}

module.exports = { createAnalyticsDashboardRouter, parseRange };
