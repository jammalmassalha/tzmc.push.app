'use strict';

async function ensureSubscriberInMysql(mysqlLogsService, user) {
    if (!mysqlLogsService || !mysqlLogsService.pool) {
        throw new Error('Subscriber database unavailable');
    }

    await mysqlLogsService.ensureSubscribeTable();
    await mysqlLogsService.pool.execute(
        `INSERT INTO \`Subscribe\`
            (\`DateTimeRegistration\`, \`User\`, \`PushType\`, \`AuthJson\`, \`AuthJsonPc\`,
             \`FullName\`, \`Staus\`, \`ExeptionStatus\`, \`ExeptionName\`, \`Upic\`,
             \`2FA\`, \`FlutterMobile\`, \`FlutterWeb\`, \`YearOfBirth\`, \`UserName\`)
         VALUES (NOW(), ?, '', '', '', '', '0', '0', '', '', '', '', '', '', '')
         ON DUPLICATE KEY UPDATE \`User\` = \`User\``,
        [user]
    );
}

async function saveLoginRegistration({ mysqlLogsService, user, code, ttlSeconds, fetchWithRetry, sheetUrl, sheetToken, storeLocally }) {
    await ensureSubscriberInMysql(mysqlLogsService, user);
    if (!await mysqlLogsService.setAuthCode(user, code, ttlSeconds)) {
        throw new Error('Unable to save verification code in subscriber database');
    }

    const response = await fetchWithRetry(sheetUrl, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ action: 'set_login_code', user, code, ttlSeconds, token: sheetToken })
    }, { timeoutMs: 15000, retries: 2, backoffMs: 600 });
    if (!response.ok) {
        throw new Error(`Failed to persist verification code (${response.status})`);
    }
    const payload = await response.json();
    if (!payload || payload.result !== 'success') {
        throw new Error(payload && payload.message ? payload.message : 'Sheet update failed');
    }
    storeLocally(user, code);
}

module.exports = { ensureSubscriberInMysql, saveLoginRegistration };
