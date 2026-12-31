'use strict';

const OUTCOMES = new Set(['passed', 'rejected', 'error']);
const MAX_BUCKETS = 256;

function createUploadScanRecorder({ pool, now = () => new Date(), logger = console }) {
    let pending = new Map();
    let flushing = false;
    function record(outcome, size) {
        if (!OUTCOMES.has(outcome)) throw new Error('Invalid upload scan outcome');
        const hour = now().toISOString().slice(0, 13).replace('T', ' ') + ':00:00';
        const key = `${hour}|${outcome}`;
        let row = pending.get(key);
        if (!row) {
            if (pending.size >= MAX_BUCKETS) {
                logger.error('[ANALYTICS] Upload scan buffer full; dropping an event');
                return;
            }
            row = { hour, outcome, scans: 0, knownSizes: 0, bytes: 0 };
            pending.set(key, row);
        }
        row.scans += 1;
        if (Number.isSafeInteger(size) && size >= 0) {
            row.knownSizes += 1;
            row.bytes += size;
        }
    }

    async function flush() {
        if (flushing || !pending.size) return;
        flushing = true;
        const batch = pending;
        pending = new Map();
        try {
            const rows = [...batch.values()];
            await pool.execute(
                `INSERT INTO \`AnalyticsUploadScans\` (\`HourUtc\`, \`Outcome\`, \`Scans\`, \`KnownSizes\`, \`Bytes\`)
                 VALUES ${rows.map(() => '(?, ?, ?, ?, ?)').join(', ')}
                 ON DUPLICATE KEY UPDATE \`Scans\` = \`Scans\` + VALUES(\`Scans\`),
                   \`KnownSizes\` = \`KnownSizes\` + VALUES(\`KnownSizes\`), \`Bytes\` = \`Bytes\` + VALUES(\`Bytes\`)`,
                rows.flatMap((row) => [row.hour, row.outcome, row.scans, row.knownSizes, row.bytes])
            );
        } catch (error) {
            logger.error('[ANALYTICS] Upload scan write failed:', error.message);
            for (const [key, row] of batch) {
                const current = pending.get(key);
                if (current) {
                    current.scans += row.scans;
                    current.knownSizes += row.knownSizes;
                    current.bytes += row.bytes;
                } else if (pending.size < MAX_BUCKETS) {
                    pending.set(key, row);
                } else {
                    logger.error('[ANALYTICS] Upload scan buffer full; dropping a bucket');
                }
            }
        } finally {
            flushing = false;
        }
    }
    return { record, flush };
}

function instrumentUploadValidation(validate, recorder, logger = console) {
    const report = (outcome, file) => {
        try {
            recorder.record(outcome, file?.size);
        } catch (error) {
            logger.error('[ANALYTICS] Upload scan reporting failed:', error.message);
        }
    };
    return async (file, options) => {
        try {
            const result = await validate(file, options);
            report(result.ok ? 'passed' : 'rejected', file);
            return result;
        } catch (error) {
            report('error', file);
            throw error;
        }
    };
}

module.exports = { createUploadScanRecorder, instrumentUploadValidation };
