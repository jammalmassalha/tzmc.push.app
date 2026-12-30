const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const { disableUsernameReset } = require('../middleware/disabled-username-reset');

test('username reset is unavailable on both route prefixes without reaching handlers', async (t) => {
    const app = express();
    app.use(['/reset-password/by-username', '/notify/reset-password/by-username'], disableUsernameReset);
    app.use((_req, res) => res.status(200).json({ reached: true }));
    const server = await new Promise((resolve) => {
        const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
    });
    t.after(() => new Promise((resolve, reject) => server.close((err) => err ? reject(err) : resolve())));
    const base = `http://127.0.0.1:${server.address().port}`;
    for (const prefix of ['/reset-password/by-username', '/notify/reset-password/by-username']) {
        for (const action of ['start', 'verify-sms', 'submit', 'status']) {
            for (const method of action === 'status' ? ['GET', 'POST'] : ['POST']) {
                const response = await fetch(`${base}${prefix}/${action}`, { method });
                assert.equal(response.status, 503);
                assert.deepEqual(await response.json(), {
                    error: 'איפוס סיסמה לפי שם משתמש אינו זמין כרגע. אנא נסה שוב מאוחר יותר.'
                });
            }
        }
    }
    assert.equal((await fetch(`${base}/reset-password/status`)).status, 200);
});
