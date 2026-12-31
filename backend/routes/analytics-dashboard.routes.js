'use strict';

const express = require('express');
const { createAnalyticsAdminChecker } = require('../services/analytics-access');
const { histogramCounts } = require('../services/analytics-http-health');
const DAY_MS = 86400000;
const UNMEASURED_METRICS = [
    'pendingSuspended', 'dormantHighValue', 'ipad', 'pushDeliveryCtr',
    'broadcastMessages', 'staleThreads', 'helpdeskDeflection', 'resetAbandonment',
    'shuttleOutcomesCapacity', 'offlineConflicts'
];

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

function createAnalyticsDashboardRouter({ pool, adminUserIds, isRestricted, workerStatus, workerRedisSnapshot, helpdeskSlaPolicy, now = () => new Date() }) {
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
                        end: filterValue(req.query.end), userId: filterValue(req.query.userId),
                        platform: filterValue(req.query.platform),
                        department: typeof req.query.department === 'string' ? req.query.department.slice(0, 64) : undefined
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
        const reference = now();
        try {
            filters = parseRange(req.query, reference);
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        try {
            const previousStart = new Date(Date.parse(filters.start) - (Date.parse(filters.endExclusive) - Date.parse(filters.start)));
            const today = Date.UTC(reference.getUTCFullYear(), reference.getUTCMonth(), reference.getUTCDate());
            const mysqlTime = (time) => new Date(time).toISOString().slice(0, 19).replace('T', ' ');
            const tomorrow = mysqlTime(today + DAY_MS);
            const [rows] = await pool.execute(
                `SELECT COUNT(*) AS total,
                    COALESCE(SUM(TRIM(COALESCE(\`Staus\`, '')) = '1' OR TRIM(COALESCE(\`ExeptionStatus\`, '')) = '1'), 0) AS approved,
                    COALESCE(SUM(TRIM(COALESCE(\`Staus\`, '')) = '0' AND TRIM(COALESCE(\`ExeptionStatus\`, '')) IN ('', '0')), 0) AS statusZero,
                    COALESCE(SUM(\`DateTimeRegistration\` >= ? AND \`DateTimeRegistration\` < ?), 0) AS registered,
                    COALESCE(SUM(\`DateTimeRegistration\` >= ? AND \`DateTimeRegistration\` < ?), 0) AS previousRegistered,
                    COALESCE(SUM(\`DateTimeRegistration\` >= ? AND \`DateTimeRegistration\` < ?), 0) AS registeredToday,
                    COALESCE(SUM(\`DateTimeRegistration\` >= ? AND \`DateTimeRegistration\` < ?), 0) AS registeredLast7Days,
                    COALESCE(SUM(\`DateTimeRegistration\` >= ? AND \`DateTimeRegistration\` < ?), 0) AS registeredLast30Days
                 FROM \`Subscribe\``,
                [filters.start.slice(0, 19).replace('T', ' '), filters.endExclusive.slice(0, 19).replace('T', ' '),
                    previousStart.toISOString().slice(0, 19).replace('T', ' '), filters.start.slice(0, 19).replace('T', ' '),
                    mysqlTime(today), tomorrow, mysqlTime(today - 6 * DAY_MS), tomorrow,
                    mysqlTime(today - 29 * DAY_MS), tomorrow]
            );
            const row = rows[0];
            return res.json({
                filters,
                users: {
                    total: Number(row.total),
                    approved: Number(row.approved),
                    statusZero: Number(row.statusZero),
                    registered: Number(row.registered),
                    previousRegistered: Number(row.previousRegistered),
                    registeredToday: Number(row.registeredToday),
                    registeredLast7Days: Number(row.registeredLast7Days),
                    registeredLast30Days: Number(row.registeredLast30Days)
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

    router.get('/message-heatmap', async (req, res) => {
        let filters;
        try {
            filters = parseRange(req.query, now());
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        try {
            const [rows] = await pool.execute(
                `SELECT MOD(FLOOR(\`ActionTimestamp\` / 86400000) + 3, 7) AS weekday,
                        MOD(FLOOR(\`ActionTimestamp\` / 3600000), 24) AS hour,
                        COUNT(*) AS sent
                 FROM \`MessageActivities\`
                 WHERE \`ActionType\` IN ('message', 'queue-message')
                   AND \`ActionTimestamp\` >= ? AND \`ActionTimestamp\` < ?
                 GROUP BY weekday, hour ORDER BY weekday, hour`,
                [Date.parse(filters.start), Date.parse(filters.endExclusive)]
            );
            const counts = new Map(rows.map((row) => [`${row.weekday}:${row.hour}`, Number(row.sent)]));
            const cells = Array.from({ length: 7 * 24 }, (_, index) => {
                const weekday = Math.floor(index / 24);
                const hour = index % 24;
                return { weekday, hour, sent: counts.get(`${weekday}:${hour}`) || 0 };
            });
            return res.json({ filters, timezone: 'UTC', cells });
        } catch (error) {
            console.error('[ANALYTICS] Message heatmap query failed:', error.message);
            return res.status(503).json({ error: 'Message heatmap unavailable' });
        }
    });

    router.get('/breakdowns', async (req, res) => {
        let filters;
        const { platform, department, ...rangeQuery } = req.query;
        try {
            filters = parseRange(rangeQuery, now());
            if (platform !== undefined && (typeof platform !== 'string' ||
                !['android', 'ios', 'web', 'windows', 'macos', 'linux', 'fuchsia'].includes(platform))) {
                throw new Error('Invalid platform');
            }
            if (department !== undefined && (typeof department !== 'string' ||
                !department.trim() || department.length > 64 || /[\x00-\x1f\x7f]/.test(department))) {
                throw new Error('Invalid department');
            }
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        const departmentFilter = department?.trim();
        filters = { ...filters, ...(platform ? { platform } : {}), ...(departmentFilter ? { department: departmentFilter } : {}) };
        const start = filters.start.slice(0, 19).replace('T', ' ');
        const end = filters.endExclusive.slice(0, 19).replace('T', ' ');
        const platformSql = platform ? ' AND `Platform` = ?' : '';
        const departmentSql = departmentFilter ? ' AND t.`department` = ?' : '';
        const departmentParams = departmentFilter ? [departmentFilter] : [];
        const queries = {
            activity: {
                sql: `SELECT COUNT(DISTINCT CASE WHEN \`ActivityDate\` = UTC_DATE() THEN \`UserId\` END) AS dau,
                        COUNT(DISTINCT CASE WHEN \`ActivityDate\` >= UTC_DATE() - INTERVAL 6 DAY AND \`ActivityDate\` <= UTC_DATE() THEN \`UserId\` END) AS wau,
                        COUNT(DISTINCT CASE WHEN \`ActivityDate\` >= UTC_DATE() - INTERVAL 29 DAY AND \`ActivityDate\` <= UTC_DATE() THEN \`UserId\` END) AS mau,
                        COALESCE(SUM(CASE WHEN \`ActivityDate\` >= ? AND \`ActivityDate\` < ? THEN \`SmsLogins\` ELSE 0 END), 0) AS smsLogins,
                        COALESCE(SUM(CASE WHEN \`ActivityDate\` >= ? AND \`ActivityDate\` < ? THEN \`WindowsLogins\` ELSE 0 END), 0) AS windowsLogins
                      FROM \`AnalyticsUserActivity\``,
                params: [start.slice(0, 10), end.slice(0, 10), start.slice(0, 10), end.slice(0, 10)],
                mapRows: (rows) => {
                    const counts = Object.fromEntries(Object.entries(rows[0]).map(([key, value]) => [key, Number(value)]));
                    if (counts.mau > 0) counts.stickinessPercent = Math.round(100 * counts.dau / counts.mau);
                    return counts;
                }
            },
            platforms: {
                sql: `SELECT COUNT(DISTINCT \`UserId\`) AS reportingUsers,
                        COUNT(DISTINCT CASE WHEN \`Platform\` = 'android' THEN \`UserId\` END) AS android,
                        COUNT(DISTINCT CASE WHEN \`Platform\` = 'ios' THEN \`UserId\` END) AS ios,
                        COUNT(DISTINCT CASE WHEN \`Platform\` = 'web' THEN \`UserId\` END) AS web,
                        COUNT(DISTINCT CASE WHEN \`Platform\` = 'windows' THEN \`UserId\` END) AS windows,
                        COUNT(DISTINCT CASE WHEN \`Platform\` = 'macos' THEN \`UserId\` END) AS macos,
                        COUNT(DISTINCT CASE WHEN \`Platform\` = 'linux' THEN \`UserId\` END) AS linux,
                        COUNT(DISTINCT CASE WHEN \`Platform\` = 'fuchsia' THEN \`UserId\` END) AS fuchsia
                      FROM \`AnalyticsClientActivity\`
                      WHERE \`ActivityDate\` >= ? AND \`ActivityDate\` < ?${platformSql}`,
                params: [start.slice(0, 10), end.slice(0, 10), ...(platform ? [platform] : [])]
            },
            versions: {
                sql: `SELECT \`AppVersion\` AS groupKey, COUNT(DISTINCT \`UserId\`) AS groupCount
                      FROM \`AnalyticsClientActivity\`
                      WHERE \`ActivityDate\` >= ? AND \`ActivityDate\` < ? AND \`AppVersion\` <> ''${platformSql}
                      GROUP BY \`AppVersion\` ORDER BY groupCount DESC, groupKey LIMIT 100`,
                params: [start.slice(0, 10), end.slice(0, 10), ...(platform ? [platform] : [])],
                grouped: true
            },
            scanner: {
                sql: `SELECT COALESCE(SUM(\`EventType\` = 'barcode'), 0) AS barcode,
                        COALESCE(SUM(\`EventType\` = 'ocr'), 0) AS ocr
                      FROM \`AnalyticsClientEvents\` WHERE \`CreatedAt\` >= ? AND \`CreatedAt\` < ?`,
                params: [start, end]
            },
            pushClientEvents: {
                sql: `SELECT COALESCE(SUM(\`EventType\` = 'pushOpen'), 0) AS pushOpen,
                        COALESCE(SUM(\`EventType\` = 'pushForegroundReceived'), 0) AS pushForegroundReceived
                      FROM \`AnalyticsClientEvents\` WHERE \`CreatedAt\` >= ? AND \`CreatedAt\` < ?`,
                params: [start, end]
            },
            httpHealth: {
                sql: `SELECT \`UpperBoundMs\`, SUM(\`Requests\`) AS Requests,
                        SUM(\`RateLimited\`) AS RateLimited, SUM(\`ServerErrors\`) AS ServerErrors
                      FROM \`AnalyticsHttpLatency\` WHERE \`MinuteUtc\` >= ? AND \`MinuteUtc\` < ?
                      GROUP BY \`UpperBoundMs\``,
                params: [start, end],
                mapRows: histogramCounts
            },
            clientOutbox: {
                sql: `SELECT COUNT(CASE WHEN \`UpdatedAt\` >= UTC_TIMESTAMP() - INTERVAL 10 MINUTE THEN 1 END) AS reportingDevices,
                        COUNT(CASE WHEN \`UpdatedAt\` < UTC_TIMESTAMP() - INTERVAL 10 MINUTE THEN 1 END) AS staleDevices,
                        COALESCE(SUM(CASE WHEN \`UpdatedAt\` >= UTC_TIMESTAMP() - INTERVAL 10 MINUTE THEN \`PendingCount\` ELSE 0 END), 0) AS outboxPending,
                        COALESCE(SUM(CASE WHEN \`UpdatedAt\` >= UTC_TIMESTAMP() - INTERVAL 10 MINUTE THEN \`RetryCount\` ELSE 0 END), 0) AS outboxRetrying
                      FROM \`AnalyticsClientOutbox\` WHERE \`UpdatedAt\` >= UTC_TIMESTAMP() - INTERVAL 30 DAY`,
                params: []
            },
            pushAttempts: {
                sql: `SELECT COALESCE(SUM(CASE WHEN \`Channel\` = 'fcm' THEN \`Accepted\` ELSE 0 END), 0) AS fcmAccepted,
                        COALESCE(SUM(CASE WHEN \`Channel\` = 'fcm' THEN \`Failed\` ELSE 0 END), 0) AS fcmFailed,
                        COALESCE(SUM(CASE WHEN \`Channel\` = 'fcm' THEN \`Pruned\` ELSE 0 END), 0) AS fcmPruned,
                        COALESCE(SUM(CASE WHEN \`Channel\` = 'webpush' THEN \`Accepted\` ELSE 0 END), 0) AS webPushAccepted,
                        COALESCE(SUM(CASE WHEN \`Channel\` = 'webpush' THEN \`Failed\` ELSE 0 END), 0) AS webPushFailed
                      FROM \`AnalyticsPushAttempts\` WHERE \`HourUtc\` >= ? AND \`HourUtc\` < ?`,
                params: [start, end]
            },
            uploadScans: {
                sql: `SELECT COALESCE(SUM(CASE WHEN \`Outcome\` = 'passed' THEN \`Scans\` ELSE 0 END), 0) AS scanPassed,
                        COALESCE(SUM(CASE WHEN \`Outcome\` = 'rejected' THEN \`Scans\` ELSE 0 END), 0) AS scanRejected,
                        COALESCE(SUM(CASE WHEN \`Outcome\` = 'error' THEN \`Scans\` ELSE 0 END), 0) AS scanErrors,
                        COALESCE(SUM(\`KnownSizes\`), 0) AS scanKnownSizes,
                        COALESCE(SUM(\`Bytes\`), 0) AS scanBytes
                      FROM \`AnalyticsUploadScans\` WHERE \`HourUtc\` >= ? AND \`HourUtc\` < ?`,
                params: [start, end],
                mapRows: (rows) => {
                    const counts = Object.fromEntries(Object.entries(rows[0]).map(([key, value]) => [key, Number(value)]));
                    const completed = counts.scanPassed + counts.scanRejected;
                    if (completed) {
                        counts.scanPassPercent = Math.round(100 * counts.scanPassed / completed);
                        counts.scanRejectedPercent = Math.round(100 * counts.scanRejected / completed);
                    }
                    return counts;
                }
            },
            messages: {
                sql: `SELECT COUNT(*) AS sent,
                        COALESCE(SUM(\`receiveDateTime\` IS NOT NULL), 0) AS delivered,
                        COALESCE(SUM(\`readDateTime\` IS NOT NULL), 0) AS \`read\`,
                        COALESCE(SUM(\`readDateTime\` IS NULL), 0) AS unread,
                        COALESCE(SUM(\`GroupId\` IS NOT NULL AND \`GroupId\` <> ''), 0) AS grouped,
                        COALESCE(SUM(\`GroupId\` IS NULL OR \`GroupId\` = ''), 0) AS direct,
                        COALESCE(SUM((\`ImageUrl\` IS NOT NULL AND \`ImageUrl\` <> '') OR (\`FileUrl\` IS NOT NULL AND \`FileUrl\` <> '')), 0) AS attachments
                      FROM \`MessageActivities\`
                      WHERE \`ActionType\` IN ('message', 'queue-message') AND \`ActionTimestamp\` >= ? AND \`ActionTimestamp\` < ?`,
                params: [Date.parse(filters.start), Date.parse(filters.endExclusive)]
            },
            messageReadLatency: {
                sql: `SELECT COALESCE(MAX(sampleCount), 0) AS readLatencySamples,
                        ROUND(AVG(latencyUs) / 1000) AS medianReadLatencyMs
                      FROM (
                        SELECT TIMESTAMPDIFF(MICROSECOND, \`sentDateTime\`, \`readDateTime\`) AS latencyUs,
                               ROW_NUMBER() OVER (ORDER BY TIMESTAMPDIFF(MICROSECOND, \`sentDateTime\`, \`readDateTime\`), \`Id\`) AS rowNum,
                               COUNT(*) OVER () AS sampleCount
                        FROM \`MessageActivities\`
                        WHERE \`ActionType\` IN ('message', 'queue-message')
                          AND \`ActionTimestamp\` >= ? AND \`ActionTimestamp\` < ?
                          AND \`sentDateTime\` IS NOT NULL AND \`readDateTime\` >= \`sentDateTime\`
                      ) AS ranked
                      WHERE rowNum IN (FLOOR((sampleCount + 1) / 2), FLOOR((sampleCount + 2) / 2))`,
                params: [Date.parse(filters.start), Date.parse(filters.endExclusive)]
            },
            helpdesk: {
                sql: `SELECT COUNT(*) AS tickets,
                        COALESCE(SUM(COALESCE(s.\`is_terminal\`, 0) = 1 OR LOWER(t.\`status\`) IN ('resolved', 'closed')), 0) AS terminal,
                        COALESCE(SUM(COALESCE(s.\`is_terminal\`, 0) <> 1 AND LOWER(t.\`status\`) NOT IN ('resolved', 'closed')), 0) AS open
                      FROM \`helpdesk_tickets\` t
                      LEFT JOIN \`helpdesk_departments\` d ON d.\`name\` = t.\`department\`
                      LEFT JOIN \`helpdesk_tickets_statuses\` s ON s.\`department_id\` = d.\`id\` AND s.\`status_key\` = t.\`status\`
                      WHERE t.\`created_at\` >= ? AND t.\`created_at\` < ?${departmentSql}`,
                params: [start, end, ...departmentParams]
            },
            helpdeskDepartments: {
                sql: `SELECT COALESCE(NULLIF(TRIM(\`department\`), ''), '(unspecified)') AS groupKey,
                        COUNT(*) AS groupCount
                      FROM \`helpdesk_tickets\` WHERE \`created_at\` >= ? AND \`created_at\` < ?
                      GROUP BY groupKey ORDER BY groupCount DESC, groupKey LIMIT 100`,
                params: [start, end],
                grouped: true
            },
            helpdeskSla: helpdeskSlaPolicy ? {
                sql: `SELECT COUNT(*) AS openTickets,
                        COALESCE(SUM(TIMESTAMPDIFF(MINUTE, t.\`created_at\`, CURRENT_TIMESTAMP()) >= ?
                          AND TIMESTAMPDIFF(MINUTE, t.\`created_at\`, CURRENT_TIMESTAMP()) < ?), 0) AS atRisk,
                        COALESCE(SUM(TIMESTAMPDIFF(MINUTE, t.\`created_at\`, CURRENT_TIMESTAMP()) >= ?), 0) AS overdue
                      FROM \`helpdesk_tickets\` t
                      LEFT JOIN \`helpdesk_departments\` d ON d.\`name\` = t.\`department\`
                      LEFT JOIN \`helpdesk_tickets_statuses\` s ON s.\`department_id\` = d.\`id\` AND s.\`status_key\` = t.\`status\`
                      WHERE t.\`created_at\` >= ? AND t.\`created_at\` < ?
                        AND COALESCE(s.\`is_terminal\`, 0) <> 1 AND LOWER(t.\`status\`) NOT IN ('resolved', 'closed')${departmentSql}`,
                params: [helpdeskSlaPolicy.targetMinutes - helpdeskSlaPolicy.riskMinutes,
                    helpdeskSlaPolicy.targetMinutes, helpdeskSlaPolicy.targetMinutes, start, end, ...departmentParams],
                mapRows: (rows) => ({
                    ...Object.fromEntries(Object.entries(rows[0]).map(([key, value]) => [key, Number(value)])),
                    slaTargetMinutes: helpdeskSlaPolicy.targetMinutes,
                    slaRiskWindowMinutes: helpdeskSlaPolicy.riskMinutes
                })
            } : { unavailable: true },
            helpdeskFirstNote: {
                sql: `SELECT COALESCE(MAX(sampleCount), 0) AS firstNoteSamples,
                        MAX(CASE WHEN rowNum = CEIL(sampleCount * 0.5) THEN durationSeconds END) AS firstNoteP50Seconds,
                        MAX(CASE WHEN rowNum = CEIL(sampleCount * 0.9) THEN durationSeconds END) AS firstNoteP90Seconds
                      FROM (
                        SELECT durationSeconds, ROW_NUMBER() OVER (ORDER BY durationSeconds) AS rowNum,
                               COUNT(*) OVER () AS sampleCount
                        FROM (
                          SELECT TIMESTAMPDIFF(SECOND, t.\`created_at\`, MIN(n.\`created_at\`)) AS durationSeconds
                          FROM \`helpdesk_tickets\` t
                          JOIN \`helpdesk_notes\` n ON n.\`ticket_id\` = t.\`id\`
                            AND n.\`author_username\` <> t.\`creator_username\`
                            AND n.\`created_at\` >= t.\`created_at\`
                          WHERE t.\`created_at\` >= ? AND t.\`created_at\` < ?${departmentSql}
                          GROUP BY t.\`id\`, t.\`created_at\`
                        ) AS samples
                      ) AS ranked`,
                params: [start, end, ...departmentParams]
            },
            helpdeskResolution: {
                sql: `SELECT COALESCE(MAX(sampleCount), 0) AS resolutionSamples,
                        MAX(CASE WHEN rowNum = CEIL(sampleCount * 0.5) THEN durationSeconds END) AS resolutionP50Seconds,
                        MAX(CASE WHEN rowNum = CEIL(sampleCount * 0.9) THEN durationSeconds END) AS resolutionP90Seconds
                      FROM (
                        SELECT durationSeconds, ROW_NUMBER() OVER (ORDER BY durationSeconds) AS rowNum,
                               COUNT(*) OVER () AS sampleCount
                        FROM (
                          SELECT TIMESTAMPDIFF(SECOND, t.\`created_at\`, MAX(h.\`created_at\`)) AS durationSeconds
                          FROM \`helpdesk_tickets\` t
                          JOIN \`helpdesk_status_history\` h ON h.\`ticket_id\` = t.\`id\` AND h.\`created_at\` >= t.\`created_at\`
                          LEFT JOIN \`helpdesk_departments\` d ON d.\`name\` = t.\`department\`
                          LEFT JOIN \`helpdesk_tickets_statuses\` currentStatus
                            ON currentStatus.\`department_id\` = d.\`id\` AND currentStatus.\`status_key\` = t.\`status\`
                          LEFT JOIN \`helpdesk_tickets_statuses\` historyStatus
                            ON historyStatus.\`department_id\` = d.\`id\` AND historyStatus.\`status_key\` = h.\`new_status\`
                          WHERE t.\`created_at\` >= ? AND t.\`created_at\` < ?${departmentSql}
                            AND (COALESCE(currentStatus.\`is_terminal\`, 0) = 1 OR LOWER(t.\`status\`) IN ('resolved', 'closed'))
                            AND (COALESCE(historyStatus.\`is_terminal\`, 0) = 1 OR LOWER(h.\`new_status\`) IN ('resolved', 'closed'))
                          GROUP BY t.\`id\`, t.\`created_at\`
                        ) AS samples
                      ) AS ranked`,
                params: [start, end, ...departmentParams]
            },
            passwordReset: {
                sql: `SELECT COUNT(*) AS requested,
                        COALESCE(SUM(\`birth_year_verified\` = 1), 0) AS birthYearVerified,
                        COALESCE(SUM(\`sms_verified\` = 1), 0) AS smsVerified,
                        COALESCE(SUM(\`new_password_encrypted\` IS NOT NULL AND \`new_password_encrypted\` <> ''), 0) AS encrypted,
                        COALESCE(SUM(\`windows_update_status\` = 'SUCCESS'), 0) AS adSuccess,
                        COALESCE(SUM(\`windows_update_status\` = 'FAILED'), 0) AS adFailed,
                        COALESCE(SUM(\`status\` = 'EXPIRED'), 0) AS expired,
                        COALESCE(SUM(\`status\` IN ('PENDING', 'VERIFIED') AND \`expires_at\` IS NOT NULL
                          AND \`expires_at\` <= CURRENT_TIMESTAMP()), 0) AS pendingPastExpiry,
                        COUNT(CASE WHEN \`windows_update_status\` = 'SUCCESS'
                            AND \`windows_update_attempted_at\` >= \`created_at\` THEN 1 END) AS adLatencySamples,
                        ROUND(AVG(CASE WHEN \`windows_update_status\` = 'SUCCESS'
                            AND \`windows_update_attempted_at\` >= \`created_at\`
                            THEN TIMESTAMPDIFF(SECOND, \`created_at\`, \`windows_update_attempted_at\`) END)) AS avgAdLatencySeconds
                      FROM \`password_reset_requests\` WHERE \`created_at\` >= ? AND \`created_at\` < ?`,
                params: [start, end]
            },
            resetErrors: {
                sql: `SELECT COALESCE(NULLIF(TRIM(\`error_code\`), ''), '(unspecified)') AS groupKey,
                        COUNT(*) AS groupCount
                      FROM \`password_reset_requests\`
                      WHERE \`windows_update_status\` = 'FAILED' AND \`created_at\` >= ? AND \`created_at\` < ?
                      GROUP BY groupKey ORDER BY groupCount DESC, groupKey LIMIT 100`,
                params: [start, end],
                grouped: true
            },
            shuttle: {
                sql: `SELECT COUNT(*) AS bookings,
                        COALESCE(SUM(\`sync_status\` = 'PENDING'), 0) AS pending,
                        COALESCE(SUM(\`sync_status\` = 'PROCESSING'), 0) AS processing,
                        COALESCE(SUM(\`sync_status\` = 'FAILED'), 0) AS failed,
                        COALESCE(SUM(\`sync_status\` = 'SYNCED'), 0) AS synced,
                        COUNT(CASE WHEN \`sync_status\` = 'SYNCED' AND \`synced_at\` >= \`created_at\` THEN 1 END) AS syncLagSamples,
                        ROUND(AVG(CASE WHEN \`sync_status\` = 'SYNCED' AND \`synced_at\` >= \`created_at\`
                          THEN TIMESTAMPDIFF(SECOND, \`created_at\`, \`synced_at\`) END)) AS avgSyncLagSeconds
                      FROM \`shuttle_orders\` WHERE \`created_at\` >= ? AND \`created_at\` < ?`,
                params: [start, end]
            },
            shuttleBacklog: {
                sql: `SELECT COALESCE(SUM(\`sync_status\` = 'PENDING'), 0) AS backlogPending,
                        COALESCE(SUM(\`sync_status\` = 'PROCESSING'), 0) AS backlogProcessing,
                        COALESCE(SUM(\`sync_status\` = 'FAILED'), 0) AS backlogFailed,
                        MAX(CASE WHEN \`sync_status\` IN ('PENDING', 'PROCESSING', 'FAILED')
                          THEN GREATEST(0, TIMESTAMPDIFF(SECOND, \`created_at\`, CURRENT_TIMESTAMP())) END) AS oldestBacklogSeconds
                      FROM \`shuttle_orders\``,
                params: []
            },
            shuttleOperations: {
                sql: `SELECT COUNT(*) AS operationsOrders,
                        COALESCE(SUM(TRIM(\`status\`) = ?), 0) AS operationsBookingRequests,
                        COALESCE(SUM(TRIM(\`status\`) = ?), 0) AS operationsCancelRequests,
                        COALESCE(SUM(\`sync_status\` = 'PENDING'), 0) AS operationsPending,
                        COALESCE(SUM(\`sync_status\` = 'PROCESSING'), 0) AS operationsProcessing,
                        COALESCE(SUM(\`sync_status\` = 'FAILED'), 0) AS operationsFailed,
                        COALESCE(SUM(\`sync_status\` = 'SYNCED'), 0) AS operationsSynced,
                        COUNT(CASE WHEN \`sync_status\` = 'SYNCED' AND \`synced_at\` >= \`created_at\` THEN 1 END) AS operationsSyncSamples,
                        ROUND(AVG(CASE WHEN \`sync_status\` = 'SYNCED' AND \`synced_at\` >= \`created_at\`
                          THEN TIMESTAMPDIFF(SECOND, \`created_at\`, \`synced_at\`) END)) AS operationsAvgSyncSeconds
                      FROM \`shuttle_operations_orders\` WHERE \`created_at\` >= ? AND \`created_at\` < ?`,
                params: ['פעיל активный', 'ביטול נסיעה отмена поезд', start, end]
            },
            shuttleOperationsBacklog: {
                sql: `SELECT COALESCE(SUM(\`sync_status\` = 'PENDING'), 0) AS operationsBacklogPending,
                        COALESCE(SUM(\`sync_status\` = 'PROCESSING'), 0) AS operationsBacklogProcessing,
                        COALESCE(SUM(\`sync_status\` = 'FAILED'), 0) AS operationsBacklogFailed,
                        MAX(CASE WHEN \`sync_status\` IN ('PENDING', 'PROCESSING', 'FAILED')
                          THEN GREATEST(0, TIMESTAMPDIFF(SECOND, \`created_at\`, CURRENT_TIMESTAMP())) END) AS operationsOldestBacklogSeconds
                      FROM \`shuttle_operations_orders\``,
                params: []
            }
        };
        const sections = await Promise.all(Object.entries(queries).map(async ([name, query]) => {
            if (query.unavailable) return [name, { available: false }];
            try {
                const [rows] = await pool.execute(query.sql, query.params);
                const counts = query.mapRows
                    ? query.mapRows(rows)
                    : query.grouped
                    ? Object.fromEntries(rows.map((row) => [row.groupKey, Number(row.groupCount)]))
                    : Object.fromEntries(Object.entries(rows[0])
                        .filter(([, value]) => value !== null && value !== undefined)
                        .map(([key, value]) => [key, Number(value)]));
                return [name, { available: true, counts }];
            } catch (error) {
                console.error(`[ANALYTICS] ${name} query failed:`, error.message);
                return [name, { available: false }];
            }
        }));
        let workerRedis = { workerStream: { available: false }, fcmQueue: { available: false } };
        if (workerRedisSnapshot) {
            try {
                workerRedis = await workerRedisSnapshot();
            } catch (error) {
                console.error('[ANALYTICS] Worker Redis snapshot failed:', error.message);
            }
        }
        return res.json({
            filters,
            sections: { ...Object.fromEntries(sections), ...workerRedis },
            unmeasured: UNMEASURED_METRICS
        });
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

    router.get('/http-errors', async (req, res) => {
        let filters;
        try {
            filters = parseRange(req.query, now());
        } catch (error) {
            return res.status(400).json({ error: error.message });
        }
        try {
            const [rows] = await pool.execute(
                `SELECT \`OccurredAt\`, \`CorrelationId\`, \`Method\`, \`StatusCode\`
                 FROM \`AnalyticsHttpErrors\` WHERE \`OccurredAt\` >= ? AND \`OccurredAt\` < ?
                 ORDER BY \`OccurredAt\` DESC, \`Id\` DESC LIMIT 100`,
                [filters.start.slice(0, 19).replace('T', ' '), filters.endExclusive.slice(0, 19).replace('T', ' ')]
            );
            return res.json({ filters, rows, limit: 100 });
        } catch (error) {
            console.error('[ANALYTICS] HTTP error lookup failed:', error.message);
            return res.status(503).json({ error: 'HTTP error data unavailable' });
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

    router.get('/worker-heartbeats', async (req, res) => {
        if (Object.keys(req.query).length) return res.status(400).json({ error: 'Unsupported filter' });
        try {
            const [rows] = await pool.execute(
                `SELECT \`InstanceId\`, \`WorkerKind\`, \`LastSeenAt\`,
                        GREATEST(0, TIMESTAMPDIFF(SECOND, \`LastSeenAt\`, UTC_TIMESTAMP())) AS ageSeconds,
                        \`LastSeenAt\` >= UTC_TIMESTAMP() - INTERVAL 90 SECOND AS fresh
                 FROM \`AnalyticsWorkerHeartbeats\`
                 WHERE \`LastSeenAt\` >= UTC_TIMESTAMP() - INTERVAL 30 DAY
                 ORDER BY \`LastSeenAt\` DESC LIMIT 100`
            );
            return res.json({ rows, limit: 100 });
        } catch (error) {
            console.error('[ANALYTICS] Worker heartbeat lookup failed:', error.message);
            return res.status(503).json({ error: 'Worker heartbeat data unavailable' });
        }
    });

    return router;
}

module.exports = { createAnalyticsDashboardRouter, parseRange };
