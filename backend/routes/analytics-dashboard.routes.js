'use strict';

const express = require('express');
const { createAnalyticsAdminChecker } = require('../services/analytics-access');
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

function createAnalyticsDashboardRouter({ pool, adminUserIds, isRestricted, workerStatus, now = () => new Date() }) {
    const isAdminUser = createAnalyticsAdminChecker(adminUserIds);
    const router = express.Router();

    router.use(async (req, res, next) => {
        res.set('Cache-Control', 'no-store');
        const actor = String(req.authSession?.user || '').trim();
        const isAdmin = isAdminUser(actor);
        let restricted = false;
        let checkFailed = false;
        if (isAdmin && isRestricted) {
            try {
                restricted = await isRestricted(actor);
            } catch (error) {
                checkFailed = true;
                console.error('[ANALYTICS] Restriction check failed:', error.message);
            }
        }
        const allowed = isAdmin && !restricted && !checkFailed;
        const filterValue = (value) => typeof value === 'string' ? value.slice(0, 40) : undefined;
        try {
            await pool.execute(
                'INSERT INTO `AnalyticsDashboardAudit` (`Actor`, `IpAddress`, `Route`, `Filters`, `Allowed`) VALUES (?, ?, ?, ?, ?)',
                [(actor || '(unauthenticated)').slice(0, 100), String(req.ip || '').slice(0, 64), req.path.slice(0, 100),
                    JSON.stringify({
                        range: filterValue(req.query.range), start: filterValue(req.query.start),
                        end: filterValue(req.query.end), userId: filterValue(req.query.userId)
                    }), allowed]
            );
        } catch (error) {
            console.error('[ANALYTICS] Audit write failed:', error.message);
            return res.status(isAdmin ? 503 : actor ? 403 : 401).json({ error: isAdmin ? 'Audit unavailable' : actor ? 'Forbidden' : 'Authentication required' });
        }
        if (!actor) return res.status(401).json({ error: 'Authentication required' });
        if (checkFailed) return res.status(503).json({ error: 'Access check unavailable' });
        if (!allowed) return res.status(403).json({ error: 'Forbidden' });
        return next();
    });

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

    router.get('/timeseries', async (req, res) => {
        let filters;
        try {
            filters = parseRange(req.query, now());
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        try {
            const [rows] = await pool.execute(
                `SELECT DATE_FORMAT(\`DateTimeRegistration\`, '%Y-%m-%d') AS day, COUNT(*) AS registered
                 FROM \`Subscribe\`
                 WHERE \`DateTimeRegistration\` >= ? AND \`DateTimeRegistration\` < ?
                 GROUP BY day ORDER BY day`,
                [filters.start.slice(0, 19).replace('T', ' '), filters.endExclusive.slice(0, 19).replace('T', ' ')]
            );
            const counts = new Map(rows.map((row) => [row.day, Number(row.registered)]));
            const registration = [];
            for (let time = Date.parse(filters.start); time < Date.parse(filters.endExclusive); time += DAY_MS) {
                const day = new Date(time).toISOString().slice(0, 10);
                registration.push({ day, registered: counts.get(day) || 0 });
            }
            return res.json({ filters, registration });
        } catch (error) {
            console.error('[ANALYTICS] Timeseries query failed:', error.message);
            return res.status(503).json({ error: 'Analytics unavailable' });
        }
    });

    router.get('/breakdowns', async (req, res) => {
        let filters;
        try {
            filters = parseRange(req.query, now());
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        const start = filters.start.slice(0, 19).replace('T', ' ');
        const end = filters.endExclusive.slice(0, 19).replace('T', ' ');
        const queries = {
            activity: {
                sql: `SELECT COUNT(DISTINCT CASE WHEN \`ActivityDate\` = UTC_DATE() THEN \`UserId\` END) AS dau,
                        COUNT(DISTINCT CASE WHEN \`ActivityDate\` >= UTC_DATE() - INTERVAL 6 DAY AND \`ActivityDate\` <= UTC_DATE() THEN \`UserId\` END) AS wau,
                        COUNT(DISTINCT CASE WHEN \`ActivityDate\` >= UTC_DATE() - INTERVAL 29 DAY AND \`ActivityDate\` <= UTC_DATE() THEN \`UserId\` END) AS mau,
                        COALESCE(SUM(CASE WHEN \`ActivityDate\` >= ? AND \`ActivityDate\` < ? THEN \`SmsLogins\` ELSE 0 END), 0) AS smsLogins,
                        COALESCE(SUM(CASE WHEN \`ActivityDate\` >= ? AND \`ActivityDate\` < ? THEN \`WindowsLogins\` ELSE 0 END), 0) AS windowsLogins
                      FROM \`AnalyticsUserActivity\``,
                params: [start.slice(0, 10), end.slice(0, 10), start.slice(0, 10), end.slice(0, 10)]
            },
            messages: {
                sql: `SELECT COUNT(*) AS sent,
                        COALESCE(SUM(\`receiveDateTime\` IS NOT NULL), 0) AS delivered,
                        COALESCE(SUM(\`readDateTime\` IS NOT NULL), 0) AS \`read\`,
                        COALESCE(SUM(\`readDateTime\` IS NULL), 0) AS unread,
                        COALESCE(SUM(\`GroupId\` IS NOT NULL AND \`GroupId\` <> ''), 0) AS grouped,
                        COALESCE(SUM((\`ImageUrl\` IS NOT NULL AND \`ImageUrl\` <> '') OR (\`FileUrl\` IS NOT NULL AND \`FileUrl\` <> '')), 0) AS attachments
                      FROM \`MessageActivities\`
                      WHERE \`ActionType\` IN ('message', 'queue-message') AND \`ActionTimestamp\` >= ? AND \`ActionTimestamp\` < ?`,
                params: [Date.parse(filters.start), Date.parse(filters.endExclusive)]
            },
            helpdesk: {
                sql: `SELECT COUNT(*) AS tickets,
                        COALESCE(SUM(COALESCE(s.\`is_terminal\`, 0) = 1 OR LOWER(t.\`status\`) IN ('resolved', 'closed')), 0) AS terminal,
                        COALESCE(SUM(COALESCE(s.\`is_terminal\`, 0) <> 1 AND LOWER(t.\`status\`) NOT IN ('resolved', 'closed')), 0) AS open
                      FROM \`helpdesk_tickets\` t
                      LEFT JOIN \`helpdesk_departments\` d ON d.\`name\` = t.\`department\`
                      LEFT JOIN \`helpdesk_tickets_statuses\` s ON s.\`department_id\` = d.\`id\` AND s.\`status_key\` = t.\`status\`
                      WHERE t.\`created_at\` >= ? AND t.\`created_at\` < ?`,
                params: [start, end]
            },
            passwordReset: {
                sql: `SELECT COUNT(*) AS requested,
                        COALESCE(SUM(\`birth_year_verified\` = 1), 0) AS birthYearVerified,
                        COALESCE(SUM(\`sms_verified\` = 1), 0) AS smsVerified,
                        COALESCE(SUM(\`new_password_encrypted\` IS NOT NULL AND \`new_password_encrypted\` <> ''), 0) AS encrypted,
                        COALESCE(SUM(\`windows_update_status\` = 'SUCCESS'), 0) AS adSuccess,
                        COALESCE(SUM(\`windows_update_status\` = 'FAILED'), 0) AS adFailed,
                        COALESCE(SUM(\`status\` = 'EXPIRED'), 0) AS expired
                      FROM \`password_reset_requests\` WHERE \`created_at\` >= ? AND \`created_at\` < ?`,
                params: [start, end]
            },
            shuttle: {
                sql: `SELECT COUNT(*) AS bookings,
                        COALESCE(SUM(\`sync_status\` = 'PENDING'), 0) AS pending,
                        COALESCE(SUM(\`sync_status\` = 'PROCESSING'), 0) AS processing,
                        COALESCE(SUM(\`sync_status\` = 'FAILED'), 0) AS failed,
                        COALESCE(SUM(\`sync_status\` = 'SYNCED'), 0) AS synced
                      FROM \`shuttle_orders\` WHERE \`created_at\` >= ? AND \`created_at\` < ?`,
                params: [start, end]
            }
        };
        const sections = await Promise.all(Object.entries(queries).map(async ([name, query]) => {
            try {
                const [rows] = await pool.execute(query.sql, query.params);
                return [name, { available: true, counts: Object.fromEntries(
                    Object.entries(rows[0]).map(([key, value]) => [key, Number(value)])
                ) }];
            } catch (error) {
                console.error(`[ANALYTICS] ${name} query failed:`, error.message);
                return [name, { available: false }];
            }
        }));
        return res.json({ filters, sections: Object.fromEntries(sections) });
    });

    router.get('/audit/export', async (req, res) => {
        let filters;
        const format = req.query.format || 'json';
        try {
            if (format !== 'json' && format !== 'csv') throw new Error('Invalid export format');
            const { format: _format, ...rangeQuery } = req.query;
            filters = parseRange(rangeQuery, now());
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        try {
            const [rows] = await pool.execute(
                `SELECT \`Actor\`, \`IpAddress\`, \`Route\`, \`Filters\`, \`Allowed\`, \`CreatedAt\`
                 FROM \`AnalyticsDashboardAudit\` WHERE \`CreatedAt\` >= ? AND \`CreatedAt\` < ?
                 ORDER BY \`Id\` DESC LIMIT 1000`,
                [filters.start.slice(0, 19).replace('T', ' '), filters.endExclusive.slice(0, 19).replace('T', ' ')]
            );
            if (format === 'json') return res.json({ filters, limit: 1000, rows });
            const columns = ['Actor', 'IpAddress', 'Route', 'Filters', 'Allowed', 'CreatedAt'];
            const cell = (value) => {
                let text = value instanceof Date ? value.toISOString() : String(value ?? '');
                if (/^[\s]*[=+\-@]/.test(text)) text = `'${text}`;
                return `"${text.replace(/"/g, '""')}"`;
            };
            const csv = [columns.map(cell).join(','), ...rows.map((row) => columns.map((key) => cell(row[key])).join(','))].join('\r\n');
            res.type('text/csv');
            res.set('Content-Disposition', 'attachment; filename="analytics-audit.csv"');
            return res.send(csv);
        } catch (error) {
            console.error('[ANALYTICS] Audit export failed:', error.message);
            return res.status(503).json({ error: 'Audit unavailable' });
        }
    });

    router.get('/failed-resets', async (req, res) => {
        let filters;
        try {
            filters = parseRange(req.query, now());
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        try {
            const [rows] = await pool.execute(
                `SELECT \`id\`, \`user_id\`, \`error_code\`, \`created_at\`, \`windows_update_attempted_at\`
                 FROM \`password_reset_requests\`
                 WHERE \`windows_update_status\` = 'FAILED' AND \`created_at\` >= ? AND \`created_at\` < ?
                 ORDER BY \`id\` DESC LIMIT 100`,
                [filters.start.slice(0, 19).replace('T', ' '), filters.endExclusive.slice(0, 19).replace('T', ' ')]
            );
            return res.json({ filters, rows, limit: 100 });
        } catch (error) {
            console.error('[ANALYTICS] Failed reset lookup failed:', error.message);
            return res.status(503).json({ error: 'Reset data unavailable' });
        }
    });

    router.get('/stuck-outbox', async (req, res) => {
        if (Object.keys(req.query).length) return res.status(400).json({ error: 'Unsupported filter' });
        const tables = ['shuttle_orders', 'shuttle_operations_orders'];
        const sections = await Promise.all(tables.map(async (table) => {
            try {
                const [rows] = await pool.execute(
                    `SELECT \`id\`, \`sync_status\`, \`retry_count\`, \`created_at\`, \`updated_at\`
                     FROM \`${table}\` WHERE \`sync_status\` IN ('PENDING', 'PROCESSING', 'FAILED')
                     ORDER BY \`updated_at\` ASC LIMIT 100`
                );
                return [table, { available: true, rows }];
            } catch (error) {
                console.error(`[ANALYTICS] ${table} outbox query failed:`, error.message);
                return [table, { available: false }];
            }
        }));
        return res.json({ sections: Object.fromEntries(sections), limitPerSection: 100 });
    });

    router.get('/user-activity', async (req, res) => {
        let filters;
        const { userId, ...rangeQuery } = req.query;
        try {
            if (typeof userId !== 'string' || !/^05\d{8}$/.test(userId)) throw new Error('Invalid user ID');
            filters = parseRange(rangeQuery, now());
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        try {
            const [rows] = await pool.execute(
                `SELECT \`ActivityDate\`, \`LastSeenAt\`, \`SmsLogins\`, \`WindowsLogins\`
                 FROM \`AnalyticsUserActivity\` WHERE \`UserId\` = ? AND \`ActivityDate\` >= ? AND \`ActivityDate\` < ?
                 ORDER BY \`ActivityDate\` DESC`,
                [userId, filters.start.slice(0, 10), filters.endExclusive.slice(0, 10)]
            );
            return res.json({ filters, userId, rows });
        } catch (error) {
            console.error('[ANALYTICS] User activity lookup failed:', error.message);
            return res.status(503).json({ error: 'Activity data unavailable' });
        }
    });

    router.get('/workers', (req, res) => {
        if (Object.keys(req.query).length) return res.status(400).json({ error: 'Unsupported filter' });
        if (typeof workerStatus !== 'function') return res.status(503).json({ error: 'Worker status unavailable' });
        try {
            return res.json({ workers: workerStatus() });
        } catch (error) {
            console.error('[ANALYTICS] Worker status failed:', error.message);
            return res.status(503).json({ error: 'Worker status unavailable' });
        }
    });

    return router;
}

module.exports = { createAnalyticsDashboardRouter, parseRange };
