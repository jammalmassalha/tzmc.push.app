const fs = require('fs');
const path = require('path');
const { getMysqlTlsOptions } = require('./backend/utils/mysql-tls-options');

function getConfig(env = process.env) {
    const host = env.LOGS_DB_HOST || '127.0.0.1';
    return {
        host,
        port: parseInt(env.LOGS_DB_PORT || '3306', 10),
        user: env.LOGS_DB_USER || 'jmassalh_subscribes',
        password: env.LOGS_DB_PASSWORD || '',
        database: env.LOGS_DB_NAME || 'jmassalh_subscribes',
        ...getMysqlTlsOptions(env, host)
    };
}

async function runMigration() {
    let connection;
    try {
        const config = getConfig();
        if (!config.password) {
            throw new Error('Set LOGS_DB_PASSWORD in the environment before running this migration');
        }
        const mysql = require('mysql2/promise');
        console.log(`\n🔧 Connecting to database: ${config.database} @ ${config.host}:${config.port}`);
        
        connection = await mysql.createConnection(config);
        console.log('✅ Connected to database\n');
        
        // Read migration file
        const migrationPath = path.join(__dirname, 'backend/migrations/03-password-reset-requests.sql');
        const sql = fs.readFileSync(migrationPath, 'utf8');
        
        // Split SQL statements and execute them
        const statements = sql.split(';').filter(stmt => stmt.trim());
        let count = 0;
        
        for (const statement of statements) {
            if (statement.trim()) {
                console.log(`📝 Executing statement ${++count}...`);
                await connection.query(statement);
            }
        }
        
        console.log(`\n✅ Migration completed successfully! (${count} statements executed)\n`);
        
        // Show created tables
        const [rows] = await connection.query(`SHOW TABLES LIKE 'password_reset%'`);
        if (rows.length > 0) {
            console.log('📊 Created tables:');
            rows.forEach(row => {
                console.log(`  ✓ ${Object.values(row)[0]}`);
            });
        }
        
        // Verify columns
        console.log('\n📋 Verifying password_reset_requests table structure...');
        const [columns] = await connection.query(`DESCRIBE password_reset_requests`);
        console.log(`   Total columns: ${columns.length}`);
        
        await connection.end();
        console.log('\n🎉 All done! Password reset tables are ready to use.\n');
        process.exit(0);
    } catch (error) {
        console.error('\n❌ Migration failed:', error.message);
        if (connection) await connection.end();
        process.exit(1);
    }
}

if (require.main === module) {
    runMigration();
}

module.exports = { getConfig };
