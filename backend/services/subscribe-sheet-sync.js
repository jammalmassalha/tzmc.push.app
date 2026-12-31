'use strict';

async function syncSubscribeSheet({ sheetService, mysqlLogsService, fetchWithRetry }) {
    if (!sheetService || !mysqlLogsService) {
        throw new Error('Subscriber database or sheet service unavailable');
    }

    let offset = 0;
    let count = 0;
    for (;;) {
        const url = sheetService.buildGoogleSheetGetUrl({
            action: 'get_subscribe_dump',
            limit: '10000',
            offset
        });
        const response = await fetchWithRetry(url, {}, {
            timeoutMs: 30000, retries: 2, backoffMs: 1000
        });
        if (!response.ok) throw new Error(`Google Sheet returned HTTP ${response.status}`);
        const payload = await response.json();
        if (!payload || payload.result !== 'success' || !Array.isArray(payload.rows)) {
            throw new Error((payload && payload.message) || 'Invalid sheet response');
        }
        if (typeof payload.hasMore !== 'boolean') {
            throw new Error('Sheet response is missing pagination information');
        }
        const nextOffset = Number(payload.nextOffset);
        if (!Number.isSafeInteger(nextOffset) || nextOffset !== offset + payload.rows.length ||
            (payload.hasMore && nextOffset <= offset)) {
            throw new Error('Invalid sheet pagination');
        }
        await mysqlLogsService.syncSubscribeRows(payload.rows);
        count += payload.rows.length;
        if (!payload.hasMore) return count;
        offset = nextOffset;
    }
}

module.exports = { syncSubscribeSheet };
