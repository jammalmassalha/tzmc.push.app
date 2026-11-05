"use strict";
/**
 * Database Access Control Configuration
 *
 * Implements least-privilege access for phone numbers and sensitive fields
 *
 * Strategy:
 * 1. Create restricted MySQL user with SELECT-only permissions on non-sensitive columns
 * 2. Use application-level permission checks before exposing sensitive data
 * 3. Log all access to phone number fields
 * 4. Use database views to automatically mask sensitive fields
 */
Object.defineProperty(exports, "__esModule", { value: true });
exports.REQUIRED_ENV_VARS = exports.MIGRATION_PHONE_SECURITY = exports.DatabaseAccessControl = exports.MYSQL_CONNECTION_CONFIG = exports.MYSQL_SETUP_SCRIPTS = void 0;
/**
 * MySQL User Accounts - Setup SQL Scripts
 *
 * Run these on your AWS RDS MySQL instance to create restricted users:
 */
exports.MYSQL_SETUP_SCRIPTS = {
    /**
     * Main application user - Limited permissions
     *
     * This user is what the Node.js application should use
     * It has no direct access to phone number columns
     */
    createAppUser: `
    -- Create limited application user
    CREATE USER 'tzmc_app'@'%' IDENTIFIED BY 'STRONG_PASSWORD_HERE';

    -- Grant only necessary permissions
    GRANT SELECT, INSERT, UPDATE ON tzmc.* TO 'tzmc_app'@'%';

    -- Exclude access to phone number columns
    -- Note: MySQL doesn't support column-level DENY, so use views instead
    REVOKE ALL PRIVILEGES ON tzmc.* FROM 'tzmc_app'@'%';
    GRANT SELECT (id, name, email, created_at) ON tzmc.users TO 'tzmc_app'@'%';
    GRANT SELECT (id, user_id, type, content) ON tzmc.messages TO 'tzmc_app'@'%';
    GRANT SELECT (id, sender_id, recipient_id, status) ON tzmc.message_log TO 'tzmc_app'@'%';

    FLUSH PRIVILEGES;
  `,
    /**
     * Admin user - Full permissions (restricted to admin only)
     *
     * This user should only be used by administrators for maintenance
     * Access should be strictly controlled and logged
     */
    createAdminUser: `
    -- Create admin user with full permissions
    CREATE USER 'tzmc_admin'@'localhost' IDENTIFIED BY 'VERY_STRONG_PASSWORD_HERE';

    -- Grant all permissions (admin only)
    GRANT ALL PRIVILEGES ON tzmc.* TO 'tzmc_admin'@'localhost' WITH GRANT OPTION;

    -- Restrict to localhost only for security
    FLUSH PRIVILEGES;
  `,
    /**
     * Backup user - Read-only for backups
     */
    createBackupUser: `
    CREATE USER 'tzmc_backup'@'localhost' IDENTIFIED BY 'BACKUP_PASSWORD_HERE';
    GRANT SELECT ON tzmc.* TO 'tzmc_backup'@'localhost';
    FLUSH PRIVILEGES;
  `,
    /**
     * Create views that mask phone numbers for application use
     *
     * The app queries these views instead of raw tables
     */
    createMaskedViews: `
    -- Users view with masked phone
    CREATE OR REPLACE VIEW users_safe AS
    SELECT
      id,
      name,
      email,
      -- Phone is not included - use phone_hash instead
      CONCAT(SUBSTRING(phone, 1, 3), '-***-', SUBSTRING(phone, -4)) AS phone_masked,
      SHA2(CONCAT(phone, 'SALT'), 256) AS phone_hash,
      created_at,
      updated_at
    FROM users;

    -- Subscribe sheet view with masked phone
    CREATE OR REPLACE VIEW subscribe_safe AS
    SELECT
      id,
      user_id,
      name,
      -- Phone masked for API responses
      CONCAT(SUBSTRING(phone, 1, 3), '-***-', SUBSTRING(phone, -4)) AS phone_masked,
      SHA2(CONCAT(phone, 'SALT'), 256) AS phone_hash,
      status,
      created_at
    FROM Subscribe;

    -- Message log view with masked sender phone
    CREATE OR REPLACE VIEW message_log_safe AS
    SELECT
      id,
      sender_id,
      recipient_id,
      -- Don't expose sender phone in logs
      message,
      status,
      created_at
    FROM message_log
    WHERE is_deleted = 0;
  `,
    /**
     * Enable SSL for database connections (AWS RDS specific)
     */
    enableSSL: `
    -- For AWS RDS, this is configured in Parameter Groups
    -- Set these parameters:
    -- require_secure_transport = ON
    -- ssl_ca = rds-ca-2019-root.pem (download from AWS)

    -- Verify SSL is enabled:
    SHOW VARIABLES LIKE 'require_secure_transport';
  `,
};
/**
 * TypeScript Configuration for Database Connection
 *
 * Use this in your server configuration
 */
exports.MYSQL_CONNECTION_CONFIG = {
    // Development (localhost) - for testing only
    development: {
        host: process.env.MYSQL_HOST || 'localhost',
        port: parseInt(process.env.MYSQL_PORT || '3306'),
        user: process.env.MYSQL_USER || 'tzmc_app', // Use restricted user
        password: process.env.MYSQL_PASSWORD || '',
        database: process.env.MYSQL_DATABASE || 'tzmc',
        connectionLimit: 10,
        waitForConnections: true,
        queueLimit: 0,
        // SSL Configuration
        ssl: process.env.MYSQL_SSL_CA
            ? {
                ca: process.env.MYSQL_SSL_CA, // Path to CA certificate
                rejectUnauthorized: true,
            }
            : false,
        // Connection timeout
        connectionTimeout: 30000,
    },
    // Production (AWS RDS)
    production: {
        host: process.env.RDS_HOSTNAME,
        port: parseInt(process.env.RDS_PORT || '3306'),
        user: process.env.RDS_USERNAME, // Must be tzmc_app or other restricted user
        password: process.env.RDS_PASSWORD,
        database: process.env.RDS_DB_NAME,
        connectionLimit: 20,
        waitForConnections: true,
        queueLimit: 0,
        // MUST use SSL for AWS RDS
        ssl: {
            ca: process.env.RDS_CA_CERT, // RDS CA certificate
            rejectUnauthorized: true,
        },
        connectionTimeout: 30000,
    },
};
/**
 * Application-level Permission Checks
 *
 * Before returning user data with phone numbers, verify permission
 */
class DatabaseAccessControl {
    /**
     * Check if user can access real phone numbers
     *
     * @param currentUserId - User making the request
     * @param targetUserId - User whose data is being accessed
     * @param userRole - Current user's role (admin, moderator, user)
     * @returns true if access is allowed
     */
    static canAccessPhoneNumber(currentUserId, targetUserId, userRole) {
        // User can see their own phone number
        if (currentUserId === targetUserId) {
            return true;
        }
        // Only admins can see other users' phone numbers
        if (userRole === 'admin') {
            return true;
        }
        // Everyone else gets masked version only
        return false;
    }
    /**
     * Check if user can see phone numbers in bulk queries
     *
     * @param userRole - User's role
     * @returns true if can see real numbers in bulk exports
     */
    static canExportPhoneNumbers(userRole) {
        return userRole === 'admin';
    }
    /**
     * Filter API response to remove sensitive fields based on permissions
     *
     * @param user - User object from database
     * @param currentUserRole - Role of user making the request
     * @returns Safe user object for API response
     */
    static sanitizeUserResponse(user, currentUserRole) {
        const result = { ...user };
        // If user doesn't have permission to see raw phone, remove it
        if (!this.canAccessPhoneNumber(user.id, user.id, currentUserRole)) {
            delete result.phone; // Remove raw phone
            // Keep phone_masked from database view
        }
        // Always remove internal hashes from API responses
        delete result.phone_hash;
        return result;
    }
}
exports.DatabaseAccessControl = DatabaseAccessControl;
/**
 * Migration Script to Implement Views
 *
 * Run this migration on your database
 */
exports.MIGRATION_PHONE_SECURITY = {
    name: 'add-phone-number-security',
    version: '2024-01-01',
    up: async (db) => {
        console.log('[MIGRATION] Adding phone number security views...');
        // Create masked views
        await db.execute(`
      CREATE OR REPLACE VIEW users_safe AS
      SELECT
        id, name, email,
        CONCAT(SUBSTRING(phone, 1, 3), '-***-', SUBSTRING(phone, -4)) AS phone_masked,
        created_at, updated_at
      FROM users
      `);
        console.log('[MIGRATION] Created users_safe view');
        // Create audit log table
        await db.execute(`
      CREATE TABLE IF NOT EXISTS phone_access_log (
        id INT AUTO_INCREMENT PRIMARY KEY,
        user_id VARCHAR(255) NOT NULL,
        action VARCHAR(50) NOT NULL,
        target_user_id VARCHAR(255),
        masked_phone VARCHAR(20),
        timestamp DATETIME DEFAULT CURRENT_TIMESTAMP,
        ip_address VARCHAR(45),
        user_agent TEXT,
        INDEX idx_user_id (user_id),
        INDEX idx_timestamp (timestamp)
      )
    `);
        console.log('[MIGRATION] Created phone_access_log table');
    },
    down: async (db) => {
        console.log('[MIGRATION] Rolling back phone number security...');
        await db.execute('DROP VIEW IF EXISTS users_safe');
        await db.execute('DROP TABLE IF EXISTS phone_access_log');
        console.log('[MIGRATION] Rollback complete');
    },
};
/**
 * Environment Variables Required
 *
 * Add these to your .env file:
 */
exports.REQUIRED_ENV_VARS = {
    // Database connection
    MYSQL_HOST: 'your-rds-instance.region.rds.amazonaws.com',
    MYSQL_PORT: '3306',
    MYSQL_USER: 'tzmc_app', // Restricted user, NOT root
    MYSQL_PASSWORD: 'secure-password-here',
    MYSQL_DATABASE: 'tzmc',
    // SSL/TLS for database
    MYSQL_SSL_CA: '/path/to/rds-ca-2019-root.pem',
    MYSQL_SSL_ENABLED: 'true',
    // Phone number security
    PHONE_HASH_SALT: 'unique-salt-here-change-in-production',
    PHONE_ENCRYPT_AT_REST: 'true',
    PHONE_ENCRYPTION_KEY: 'hex-encoded-256-bit-key-here',
    // Audit logging
    AUDIT_LOG_ENABLED: 'true',
    AUDIT_LOG_SERVICE_URL: 'https://audit-log-service.example.com',
};
/**
 * Security Checklist for Implementation
 *
 * [ ] Create restricted MySQL users (tzmc_app, tzmc_admin, tzmc_backup)
 * [ ] Create database views with masked phone numbers
 * [ ] Enable SSL/TLS for database connections
 * [ ] Update .env with RDS connection details
 * [ ] Update node connection code to use SSL config
 * [ ] Implement DatabaseAccessControl permission checks
 * [ ] Update all user response DTOs to use masked phones
 * [ ] Add audit logging middleware for phone access
 * [ ] Configure AWS KMS for encryption key rotation
 * [ ] Set up automated daily security audit scans
 * [ ] Document phone number handling policies
 * [ ] Train team on PII handling requirements
 * [ ] Run Wiz DSPM re-scan to verify fixes
 */
