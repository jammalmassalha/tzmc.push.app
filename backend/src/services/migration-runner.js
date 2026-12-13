/**
 * Database Migration Runner
 * Automatically runs SQL migration files from backend/migrations/ directory
 * Ensures database schema is up-to-date on startup
 */

const fs = require('fs');
const path = require('path');

class MigrationRunner {
    constructor(pool) {
        this.pool = pool;
        this.migrationsDir = path.join(__dirname, '../../migrations');
    }

    /**
     * Run all pending migrations
     * @returns {Promise<{success: boolean, executed: string[], errors: string[]}>}
     */
    async runPendingMigrations() {
        const result = {
            success: true,
            executed: [],
            errors: []
        };

        try {
            // Get list of migration files
            if (!fs.existsSync(this.migrationsDir)) {
                console.log('[MIGRATIONS] No migrations directory found');
                return result;
            }

            const files = fs.readdirSync(this.migrationsDir)
                .filter(f => f.endsWith('.sql'))
                .sort();

            if (files.length === 0) {
                console.log('[MIGRATIONS] No SQL migration files found');
                return result;
            }

            console.log(`[MIGRATIONS] Found ${files.length} migration files`);

            // Execute each migration
            for (const file of files) {
                try {
                    const filePath = path.join(this.migrationsDir, file);
                    const sql = fs.readFileSync(filePath, 'utf8');

                    // Split by semicolon and filter empty statements
                    const statements = sql
                        .split(';')
                        .map(s => s.trim())
                        .filter(s => s.length > 0);

                    console.log(`[MIGRATIONS] Running ${file} (${statements.length} statements)...`);

                    const connection = await this.pool.getConnection();
                    try {
                        for (const statement of statements) {
                            await connection.execute(statement);
                        }
                        result.executed.push(file);
                        console.log(`[MIGRATIONS] ✓ ${file} executed successfully`);
                    } finally {
                        connection.release();
                    }
                } catch (error) {
                    // Check if error is from "already exists" - this is OK for idempotent migrations
                    if (error.message.includes('already exists') || 
                        error.message.includes('key name') ||
                        error.message.includes('Duplicate key name') ||
                        error.message.includes('already has a unique constraint')) {
                        console.log(`[MIGRATIONS] ℹ ${file} already applied (idempotent)`);
                        result.executed.push(file);
                    } else if (error.message.includes('no such key') || 
                               error.message.includes('check that column/key exists')) {
                        // Key doesn't exist - probably old migration, skip
                        console.log(`[MIGRATIONS] ℹ ${file} skipped (old/not applicable)`);
                        result.executed.push(file);
                    } else {
                        result.errors.push(`${file}: ${error.message}`);
                        result.success = false;
                        console.error(`[MIGRATIONS] ✗ ${file} failed:`, error.message);
                    }
                }
            }

            if (result.errors.length > 0) {
                console.error('[MIGRATIONS] Some migrations failed:', result.errors);
            } else {
                console.log(`[MIGRATIONS] ✓ All ${result.executed.length} migrations completed`);
            }

            return result;
        } catch (error) {
            console.error('[MIGRATIONS] Fatal error:', error);
            result.success = false;
            result.errors.push(`Fatal: ${error.message}`);
            return result;
        }
    }
}

module.exports = MigrationRunner;
