'use strict';

const crypto = require('crypto');
const bounds = [50, 100, 250, 500, 1000, 2500, 5000, 10000];
const MAX_BUCKETS = 2048;
const MAX_ERRORS = 2048;

function histogramCounts(rows) {
    const sorted = rows.map((row) => ({
        upper: Number(row.UpperBoundMs),
        count: Number(row.Requests),
        limited: Number(row.RateLimited),
        errors: Number(row.ServerErrors)
    })).sort((a, b) => (a.upper || Infinity) - (b.upper || Infinity));
    const total = sorted.reduce((sum, row) => sum + row.count, 0);
    const counts = {
        httpRequests: total,
        httpRateLimited: sorted.reduce((sum, row) => sum + row.limited, 0),
        httpServerErrors: sorted.reduce((sum, row) => sum + row.errors, 0)
    };
    for (const percentile of [95, 99]) {
        if (!total) continue;
        const target = Math.ceil(total * percentile / 100);
        let seen = 0;
        const bucket = sorted.find((row) => (seen += row.count) >= target);
        if (bucket.upper) counts[`httpP${percentile}UpperMs`] = bucket.upper;
        else counts[`httpP${percentile}AtLeastMs`] = bounds[bounds.length - 1];
    }
    return counts;
}

function createHttpHealthRecorder({ pool, logger = console, now = () => new Date(), clock = () => process.hrtime.bigint() }) {
    let pending = new Map();
    let pendingErrors = [];
    let flushing = false;

    async function flush() {
        if (flushing || (!pending.size && !pendingErrors.length)) return;
        flushing = true;
        const batch = pending;
        const errorBatch = pendingErrors;
        pending = new Map();
        pendingErrors = [];
        try {
            const rows = [...batch.values()];
            if (rows.length) {
                try {
                    const placeholders = rows.map(() => '(?, ?, ?, ?, ?)').join(', ');
                    await pool.execute(
                        `INSERT INTO \`AnalyticsHttpLatency\` (\`MinuteUtc\`, \`UpperBoundMs\`, \`Requests\`, \`RateLimited\`, \`ServerErrors\`)
                         VALUES ${placeholders}
                         ON DUPLICATE KEY UPDATE \`Requests\` = \`Requests\` + VALUES(\`Requests\`),
                           \`RateLimited\` = \`RateLimited\` + VALUES(\`RateLimited\`),
                           \`ServerErrors\` = \`ServerErrors\` + VALUES(\`ServerErrors\`)`,
                        rows.flatMap((row) => [row.minute, row.upper, row.requests, row.limited, row.errors])
                    );
                } catch (error) {
                    logger.error('[ANALYTICS] HTTP histogram write failed:', error.message);
                    for (const [key, row] of batch) {
                        const current = pending.get(key);
                        if (current) {
                            current.requests += row.requests;
                            current.limited += row.limited;
                            current.errors += row.errors;
                        } else if (pending.size < MAX_BUCKETS) {
                            pending.set(key, row);
                        } else {
                            logger.error('[ANALYTICS] HTTP histogram buffer full; dropping a bucket');
                        }
                    }
                }
            }
            if (errorBatch.length) {
                try {
                    const placeholders = errorBatch.map(() => '(?, ?, ?, ?)').join(', ');
                    await pool.execute(
                        `INSERT INTO \`AnalyticsHttpErrors\` (\`OccurredAt\`, \`CorrelationId\`, \`Method\`, \`StatusCode\`) VALUES ${placeholders}`,
                        errorBatch.flat()
                    );
                } catch (error) {
                    logger.error('[ANALYTICS] HTTP error write failed:', error.message);
                    const merged = errorBatch.concat(pendingErrors);
                    if (merged.length > MAX_ERRORS) logger.error('[ANALYTICS] HTTP error buffer full; dropping events');
                    pendingErrors = merged.slice(0, MAX_ERRORS);
                }
            }
        } finally {
            flushing = false;
        }
    }

    function middleware(req, res, next) {
        const start = clock();
        const correlationId = crypto.randomUUID();
        res.setHeader('X-Correlation-ID', correlationId);
        res.once('finish', () => {
            const completedAt = now();
            const minute = completedAt.toISOString().slice(0, 16).replace('T', ' ') + ':00';
            const elapsedMs = Number(clock() - start) / 1e6;
            const upper = bounds.find((bound) => elapsedMs <= bound) || 0;
            const key = `${minute}|${upper}`;
            let row = pending.get(key);
            if (!row) {
                if (pending.size >= MAX_BUCKETS) {
                    logger.error('[ANALYTICS] HTTP histogram buffer full; dropping a request');
                } else {
                    row = { minute, upper, requests: 0, limited: 0, errors: 0 };
                    pending.set(key, row);
                }
            }
            if (row) {
                row.requests += 1;
                if (res.statusCode === 429) row.limited += 1;
                if (res.statusCode >= 500) row.errors += 1;
            }
            if (res.statusCode >= 500) {
                const method = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'].includes(req.method)
                    ? req.method : 'OTHER';
                logger.error(`[HTTP] correlationId=${correlationId} method=${method} status=${res.statusCode}`);
                if (pendingErrors.length < MAX_ERRORS) {
                    pendingErrors.push([completedAt.toISOString().slice(0, 19).replace('T', ' '), correlationId, method, res.statusCode]);
                } else {
                    logger.error('[ANALYTICS] HTTP error buffer full; dropping an event');
                }
            }
        });
        next();
    }

    return { middleware, flush };
}

module.exports = { createHttpHealthRecorder, histogramCounts };
