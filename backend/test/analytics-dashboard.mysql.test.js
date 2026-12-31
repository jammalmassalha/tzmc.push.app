'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const mysql = require('mysql2/promise');
const { createAnalyticsDashboardRouter } = require('../routes/analytics-dashboard.routes');

const uri = process.env.ANALYTICS_TEST_MYSQL_URL;

test('MySQL registration windows match direct queries and every access is audited', {
    skip: !uri && 'Set ANALYTICS_TEST_MYSQL_URL to run the MySQL integration test'
}, async () => {
    const connection = await mysql.createConnection({
        uri,
        ...(process.env.ANALYTICS_TEST_MYSQL_SOCKET ? { socketPath: process.env.ANALYTICS_TEST_MYSQL_SOCKET } : {})
    });
    let server;
    try {
        await connection.query(`CREATE TEMPORARY TABLE \`Subscribe\` (
            \`User\` VARCHAR(20), \`DateTimeRegistration\` DATETIME,
            \`Staus\` VARCHAR(5), \`ExeptionStatus\` VARCHAR(5)
        )`);
        await connection.query(`CREATE TEMPORARY TABLE \`AnalyticsDashboardAudit\` (
            \`Actor\` VARCHAR(100), \`IpAddress\` VARCHAR(64), \`Route\` VARCHAR(100),
            \`Filters\` TEXT, \`Allowed\` BOOLEAN
        )`);
        await connection.query(`INSERT INTO \`Subscribe\` VALUES
            ('1', '2026-11-30 23:59:59', '1', '0'),
            ('2', '2026-12-01 00:00:00', '0', '0'),
            ('3', '2026-12-23 23:59:59', '0', '1'),
            ('4', '2026-12-24 00:00:00', '0', '0'),
            ('5', '2026-12-29 23:59:59', '1', '0'),
            ('6', '2026-12-30 00:00:00', '0', '0'),
            ('7', '2026-12-30 23:59:59', '1', '0'),
            ('8', '2026-12-31 00:00:00', '0', '0')`);

        const app = express();
        app.use((req, _res, next) => {
            if (req.headers['x-test-user']) req.authSession = { user: req.headers['x-test-user'] };
            next();
        });
        app.use(createAnalyticsDashboardRouter({
            pool: connection,
            now: () => new Date('2026-12-30T12:00:00Z'),
            isRestricted: async () => false
        }));
        server = await new Promise((resolve) => {
            const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
        });
        const base = `http://127.0.0.1:${server.address().port}`;
        for (const [range, start] of [
            ['today', '2026-12-30'], ['7d', '2026-12-24'], ['30d', '2026-12-01']
        ]) {
            const [direct] = await connection.execute(
                'SELECT COUNT(*) AS n FROM `Subscribe` WHERE `DateTimeRegistration` >= ? AND `DateTimeRegistration` < ?',
                [start, '2026-12-31']
            );
            for (const user of ['0546799693', '0505203520']) {
                const response = await fetch(`${base}/summary?range=${range}`, { headers: { 'x-test-user': user } });
                assert.equal(response.status, 200);
                assert.equal((await response.json()).users.registered, direct[0].n);
            }
            const response = await fetch(`${base}/timeseries?range=${range}`, { headers: { 'x-test-user': '0546799693' } });
            assert.equal(response.status, 200);
            assert.equal((await response.json()).registration.reduce((sum, point) => sum + point.registered, 0), direct[0].n);
        }
        const denied = await fetch(`${base}/summary`, { headers: { 'x-test-user': '0500000000' } });
        assert.equal(denied.status, 403);
        const [audit] = await connection.query('SELECT COUNT(*) AS n, SUM(`Allowed` = 0) AS denied FROM `AnalyticsDashboardAudit`');
        assert.equal(audit[0].n, 10);
        assert.equal(Number(audit[0].denied), 1);
    } finally {
        if (server) await new Promise((resolve) => server.close(resolve));
        await connection.end();
    }
});
