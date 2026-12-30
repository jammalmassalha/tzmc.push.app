'use strict';

async function syncLoginDirectory({ user, mysqlLogsService, fetchWithRetry, directoryUrl }) {
    const response = await fetchWithRetry(directoryUrl, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ username: user })
    }, { timeoutMs: 20000, retries: 0 });
    if (!response.ok) throw new Error('Employee directory request failed');

    const payload = await response.json();
    if (!payload || !['0', '1'].includes(payload.status) ||
        !payload.user || typeof payload.user !== 'object' || Array.isArray(payload.user)) {
        throw new Error('Invalid employee directory response');
    }

    const details = payload.user;
    for (const key of ['FullName', 'YearOfBirth', 'UserName', 'UserID']) {
        if (typeof details[key] !== 'string') throw new Error('Invalid employee directory response');
    }
    if (payload.status === '1' && (!details.FullName.trim() || !String(details.UserID || '').trim())) {
        throw new Error('Incomplete employee directory response');
    }

    const [result] = await mysqlLogsService.pool.execute(
        `UPDATE \`Subscribe\`
         SET \`Staus\` = ?,
             \`FullName\` = COALESCE(NULLIF(?, ''), \`FullName\`),
             \`YearOfBirth\` = COALESCE(NULLIF(?, ''), \`YearOfBirth\`),
             \`UserName\` = COALESCE(NULLIF(?, ''), \`UserName\`),
             \`EmployeeID\` = COALESCE(NULLIF(?, ''), \`EmployeeID\`),
             \`DirectoryStatusManaged\` = 1
         WHERE \`User\` = ?`,
        [payload.status, details.FullName.trim(), details.YearOfBirth.trim(), details.UserName.trim(), details.UserID.trim(), user]
    );
    if (!result || !result.affectedRows) throw new Error('Subscriber not found');
}

module.exports = { syncLoginDirectory };
