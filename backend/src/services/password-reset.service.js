/**
 * Password Reset Service
 * Handles password reset requests with encryption and database persistence
 * Replaces Google Sheets integration with MySQL database
 */

const crypto = require('crypto');

class PasswordResetService {
    /**
     * @param {Object} pool - MySQL connection pool
     * @param {string} encryptionKey - 32-byte encryption key (use env variable)
     */
    constructor(pool, encryptionKey) {
        this.pool = pool;
        this.encryptionKey = Buffer.from(encryptionKey, 'hex');
        
        if (this.encryptionKey.length !== 32) {
            throw new Error('Encryption key must be 32 bytes (use crypto.randomBytes(32).toString("hex"))');
        }
    }

    /**
     * Encrypt a password using AES-256-GCM
     * @param {string} password - Password to encrypt
     * @returns {string} Encrypted password with IV and auth tag in format: iv:authTag:encryptedData
     */
    encryptPassword(password) {
        const iv = crypto.randomBytes(16);
        const cipher = crypto.createCipheriv('aes-256-gcm', this.encryptionKey, iv);
        
        let encrypted = cipher.update(password, 'utf8', 'hex');
        encrypted += cipher.final('hex');
        
        const authTag = cipher.getAuthTag();
        
        // Format: iv:authTag:encryptedData (all hex)
        return `${iv.toString('hex')}:${authTag.toString('hex')}:${encrypted}`;
    }

    /**
     * Decrypt a password
     * @param {string} encryptedPassword - Encrypted password in format: iv:authTag:encryptedData
     * @returns {string} Decrypted password
     */
    decryptPassword(encryptedPassword) {
        const parts = encryptedPassword.split(':');
        if (parts.length !== 3) {
            throw new Error('Invalid encrypted password format');
        }

        const iv = Buffer.from(parts[0], 'hex');
        const authTag = Buffer.from(parts[1], 'hex');
        const encrypted = parts[2];

        const decipher = crypto.createDecipheriv('aes-256-gcm', this.encryptionKey, iv);
        decipher.setAuthTag(authTag);

        try {
            let decrypted = decipher.update(encrypted, 'hex', 'utf8');
            decrypted += decipher.final('utf8');
            return decrypted;
        } catch (error) {
            throw new Error('Password decryption failed - possible tampering or wrong key');
        }
    }

    /**
     * Create a new password reset request
     * @param {string} userId - User ID
     * @param {string} requestType - Type of request: VERIFY_YEAR, SUBMIT_PASSWORD, BY_USERNAME
     * @param {Object} options - Additional options
     * @returns {Promise<number>} Request ID
     */
    async createRequest(userId, requestType, options = {}) {
        const expiresAt = new Date(Date.now() + (24 * 60 * 60 * 1000)); // 24 hours
        
        const connection = await this.pool.getConnection();
        try {
            // Check for existing active (PENDING or VERIFIED) request
            const checkSql = `
                SELECT id FROM password_reset_requests 
                WHERE user_id = ? AND request_type = ? AND status IN ('PENDING', 'VERIFIED')
                LIMIT 1
            `;
            const [existing] = await connection.execute(checkSql, [userId, requestType]);
            
            if (existing.length > 0) {
                throw new Error(`An active password reset request already exists for this user (ID: ${existing[0].id})`);
            }
            
            const sql = `
                INSERT INTO password_reset_requests 
                (user_id, request_type, status, ip_address, user_agent, expires_at, attempt_count)
                VALUES (?, ?, ?, ?, ?, ?, ?)
            `;
            
            const [result] = await connection.execute(sql, [
                userId,
                requestType,
                'PENDING',
                options.ipAddress || null,
                options.userAgent || null,
                expiresAt,
                1
            ]);
            
            const requestId = result.insertId;
            
            // Audit log
            await this.logAudit(connection, requestId, 'create_request', null, 'PENDING', {
                requestType,
                ...options
            });
            
            return requestId;
        } finally {
            connection.release();
        }
    }

    /**
     * Store birth year verification
     * @param {number} requestId - Request ID
     * @param {string} birthYear - Birth year (4 digits)
     * @returns {Promise<void>}
     */
    async storeBirthYear(requestId, birthYear) {
        const sql = `
            UPDATE password_reset_requests 
            SET birth_year = ? 
            WHERE id = ?
        `;
        
        const connection = await this.pool.getConnection();
        try {
            await connection.execute(sql, [birthYear, requestId]);
            await this.logAudit(connection, requestId, 'store_birth_year', 'PENDING', 'PENDING', {
                birthYear
            });
        } finally {
            connection.release();
        }
    }

    /**
     * Verify birth year matches stored value
     * @param {number} requestId - Request ID
     * @param {string} providedBirthYear - Birth year provided by user
     * @param {string} actualBirthYear - Actual birth year from system
     * @returns {Promise<boolean>} True if verified
     */
    async verifyBirthYear(requestId, providedBirthYear, actualBirthYear) {
        const verified = providedBirthYear === actualBirthYear;
        const statusBefore = 'PENDING';
        const statusAfter = verified ? 'VERIFIED' : 'FAILED';
        
        const sql = `
            UPDATE password_reset_requests 
            SET birth_year_verified = ?, 
                birth_year_verified_at = ?,
                status = ?
            WHERE id = ?
        `;
        
        const connection = await this.pool.getConnection();
        try {
            await connection.execute(sql, [
                verified ? 1 : 0,
                new Date(),
                statusAfter,
                requestId
            ]);
            
            await this.logAudit(connection, requestId, 'verify_birth_year', statusBefore, statusAfter, {
                verified,
                message: verified ? 'Birth year matched' : 'Birth year mismatch'
            });
            
            return verified;
        } finally {
            connection.release();
        }
    }

    /**
     * Store encrypted password
     * @param {number} requestId - Request ID
     * @param {string} newPassword - New password (will be encrypted)
     * @returns {Promise<void>}
     */
    async storeEncryptedPassword(requestId, newPassword) {
        const encryptedPassword = this.encryptPassword(newPassword);
        
        const sql = `
            UPDATE password_reset_requests 
            SET new_password_encrypted = ?,
                status = 'COMPLETED',
                password_set_at = NOW()
            WHERE id = ?
        `;
        
        const connection = await this.pool.getConnection();
        try {
            console.log('[PASSWORD-RESET] storeEncryptedPassword START:', {
                requestId,
                passwordLength: newPassword.length,
                encryptedLength: encryptedPassword.length
            });

            const result = await connection.execute(sql, [encryptedPassword, requestId]);
            
            console.log('[PASSWORD-RESET] storeEncryptedPassword RESULT:', {
                requestId,
                affectedRows: result[0].affectedRows,
                changedRows: result[0].changedRows
            });

            if (result[0].affectedRows === 0) {
                console.error('[PASSWORD-RESET] storeEncryptedPassword NO ROWS AFFECTED:', {
                    requestId,
                    sql,
                    params: [encryptedPassword.substring(0, 20) + '...', requestId]
                });
                throw new Error(`No request found with ID ${requestId}`);
            }

            await this.logAudit(connection, requestId, 'store_encrypted_password', 'VERIFIED', 'COMPLETED', {
                message: 'Password encrypted and stored'
            });

            console.log('[PASSWORD-RESET] storeEncryptedPassword SUCCESS:', {
                requestId,
                status: 'COMPLETED'
            });
        } catch (err) {
            console.error('[PASSWORD-RESET] storeEncryptedPassword ERROR:', {
                requestId,
                error: err.message,
                stack: err.stack
            });
            throw err;
        } finally {
            connection.release();
        }
    }

    /**
     * Update Windows password update status
     * @param {number} requestId - Request ID
     * @param {string} status - Status: PENDING, IN_PROGRESS, SUCCESS, FAILED
     * @param {string} response - Response message from Windows
     * @returns {Promise<void>}
     */
    async updateWindowsStatus(requestId, status, response = null) {
        // First get current status to avoid overwriting COMPLETED
        const currentRequest = await this.getRequest(requestId);
        if (!currentRequest) {
            throw new Error(`Request ${requestId} not found`);
        }
        
        // If status is already COMPLETED (password was submitted), don't revert it
        const shouldPreserveStatus = currentRequest.status === 'COMPLETED';
        
        const sql = `
            UPDATE password_reset_requests 
            SET windows_update_status = ?,
                windows_update_response = ?,
                windows_update_attempted_at = ?
                ${!shouldPreserveStatus ? ', status = ?' : ''}
            WHERE id = ?
        `;
        
        const finalStatus = status === 'SUCCESS' ? 'COMPLETED' : (status === 'FAILED' ? 'FAILED' : 'PENDING');
        
        const connection = await this.pool.getConnection();
        try {
            const params = shouldPreserveStatus 
                ? [status, response, new Date(), requestId]
                : [status, response, new Date(), finalStatus, requestId];
            
            await connection.execute(sql, params);
            
            await this.logAudit(connection, requestId, 'update_windows_status', null, shouldPreserveStatus ? currentRequest.status : finalStatus, {
                windowsStatus: status,
                response,
                preservedStatus: shouldPreserveStatus
            });
        } finally {
            connection.release();
        }
    }

    /**
     * Get request by ID
     * @param {number} requestId - Request ID
     * @returns {Promise<Object|null>} Request object or null
     */
    async getRequest(requestId) {
        const sql = 'SELECT * FROM password_reset_requests WHERE id = ?';
        const connection = await this.pool.getConnection();
        
        try {
            const [rows] = await connection.execute(sql, [requestId]);
            return rows.length > 0 ? rows[0] : null;
        } finally {
            connection.release();
        }
    }

    async getLatestSubmittedRequest(userId, requestId = null) {
        let sql = `
            SELECT id, status, windows_update_status, created_at, password_set_at
            FROM password_reset_requests
            WHERE user_id = ?
              AND request_type IN ('VERIFY_YEAR', 'SUBMIT_PASSWORD')
              AND password_set_at IS NOT NULL
              AND (expires_at IS NULL OR expires_at > NOW())
        `;
        const params = [userId];
        if (requestId !== null && requestId !== undefined && requestId !== '') {
            sql += ' AND id = ?';
            params.push(requestId);
        }
        sql += ' ORDER BY id DESC LIMIT 1';

        const connection = await this.pool.getConnection();
        try {
            const [rows] = await connection.execute(sql, params);
            return rows.length > 0 ? rows[0] : null;
        } finally {
            connection.release();
        }
    }

    /**
     * Get active request for user
     * @param {string} userId - User ID
     * @param {string} requestType - Request type (optional)
     * @returns {Promise<Object|null>} Request object or null
     */
    async getActiveRequest(userId, requestType = null) {
        let sql = `
            SELECT * FROM password_reset_requests 
            WHERE user_id = ? 
            AND status IN ('PENDING', 'VERIFIED')
            AND (expires_at IS NULL OR expires_at > NOW())
        `;
        
        const params = [userId];
        
        if (requestType) {
            sql += ' AND request_type = ?';
            params.push(requestType);
        }
        
        sql += ' ORDER BY created_at DESC LIMIT 1';
        
        const connection = await this.pool.getConnection();
        try {
            const [rows] = await connection.execute(sql, params);
            return rows.length > 0 ? rows[0] : null;
        } finally {
            connection.release();
        }
    }

    /**
     * Delete request (cleanup)
     * @param {number} requestId - Request ID
     * @returns {Promise<void>}
     */
    async deleteRequest(requestId) {
        const sql = 'DELETE FROM password_reset_requests WHERE id = ?';
        const connection = await this.pool.getConnection();
        
        try {
            const request = await this.getRequest(requestId);
            await connection.execute(sql, [requestId]);
            
            if (request) {
                await this.logAudit(connection, requestId, 'delete_request', request.status, null, {
                    message: 'Request deleted/cleanup'
                });
            }
        } finally {
            connection.release();
        }
    }

    /**
     * Clean expired requests
     * @returns {Promise<number>} Number of deleted requests
     */
    async cleanupExpiredRequests() {
        const sql = `
            DELETE FROM password_reset_requests 
            WHERE expires_at IS NOT NULL 
            AND expires_at < NOW()
        `;
        
        const connection = await this.pool.getConnection();
        try {
            const [result] = await connection.execute(sql);
            console.log(`[PASSWORD_RESET] Cleaned up ${result.affectedRows} expired requests`);
            return result.affectedRows;
        } finally {
            connection.release();
        }
    }

    /**
     * Get audit log for request
     * @param {number} requestId - Request ID
     * @returns {Promise<Array>} Audit log entries
     */
    async getAuditLog(requestId) {
        const sql = `
            SELECT * FROM password_reset_audit_log 
            WHERE request_id = ? 
            ORDER BY created_at DESC
        `;
        
        const connection = await this.pool.getConnection();
        try {
            const [rows] = await connection.execute(sql, [requestId]);
            return rows;
        } finally {
            connection.release();
        }
    }

    /**
     * Log audit entry (internal)
     * @private
     */
    async logAudit(connection, requestId, action, statusBefore, statusAfter, details = {}) {
        const sql = `
            INSERT INTO password_reset_audit_log 
            (request_id, action, status_before, status_after, details)
            VALUES (?, ?, ?, ?, ?)
        `;
        
        await connection.execute(sql, [
            requestId,
            action,
            statusBefore,
            statusAfter,
            JSON.stringify(details)
        ]);
    }

    /**
     * Get password reset statistics
     * @returns {Promise<Object>} Stats object
     */
    async getStatistics() {
        const sql = `
            SELECT 
                COUNT(*) as total,
                SUM(CASE WHEN status = 'PENDING' THEN 1 ELSE 0 END) as pending,
                SUM(CASE WHEN status = 'VERIFIED' THEN 1 ELSE 0 END) as verified,
                SUM(CASE WHEN status = 'COMPLETED' THEN 1 ELSE 0 END) as completed,
                SUM(CASE WHEN status = 'FAILED' THEN 1 ELSE 0 END) as failed,
                SUM(CASE WHEN windows_update_status = 'IN_PROGRESS' THEN 1 ELSE 0 END) as windows_in_progress
            FROM password_reset_requests
            WHERE created_at > DATE_SUB(NOW(), INTERVAL 7 DAY)
        `;
        
        const connection = await this.pool.getConnection();
        try {
            const [rows] = await connection.execute(sql);
            return rows[0] || {};
        } finally {
            connection.release();
        }
    }

    /**
     * Get all NEW password reset requests (VERIFIED status, waiting for Windows AD update)
     * This is called by the AD-connected server to fetch pending requests
     * Includes username from Subscribe table and decrypted password
     * @param {number} limit - Maximum number of requests to return (default: 50)
     * @param {number} offset - Offset for pagination (default: 0)
     * @returns {Promise<Array>} Array of new requests ready for Windows update
     */
    async getNewRequests(limit = 50, offset = 0) {
        const sql = `
            SELECT 
                prr.id,
                prr.user_id,
                prr.request_type,
                prr.status,
                prr.birth_year,
                prr.windows_update_status,
                prr.new_password_encrypted,
                prr.created_at,
                prr.expires_at,
                prr.attempt_count,
                s.UserName,
                s.FullName
            FROM password_reset_requests prr
            LEFT JOIN Subscribe s ON s.User COLLATE utf8mb4_unicode_ci = prr.user_id COLLATE utf8mb4_unicode_ci
            WHERE prr.status = 'COMPLETED'
            AND prr.new_password_encrypted IS NOT NULL
            AND (prr.windows_update_status IS NULL OR prr.windows_update_status IN ('FAILED', 'PENDING'))
            AND (prr.expires_at IS NULL OR prr.expires_at > NOW())
            ORDER BY prr.created_at ASC
            LIMIT ${limit} OFFSET ${offset}
        `;
        
        const connection = await this.pool.getConnection();
        try {
            const [rows] = await connection.execute(sql);
            
            // Decrypt passwords and return with username from Subscribe table
            return rows.map(row => ({
                id: row.id,
                user_id: row.user_id,
                username: row.UserName || row.user_id,  // Fallback to user_id if username not found
                full_name: row.FullName,
                request_type: row.request_type,
                status: row.status,
                windows_update_status: row.windows_update_status,
                password: row.new_password_encrypted ? this.decryptPassword(row.new_password_encrypted) : null,
                created_at: row.created_at,
                attempt_count: row.attempt_count
            }));
        } finally {
            connection.release();
        }
    }

    /**
     * Get total count of NEW requests (for pagination)
     * @returns {Promise<number>} Count of new requests
     */
    async getNewRequestsCount() {
        const sql = `
            SELECT COUNT(*) as count
            FROM password_reset_requests
            WHERE status = 'COMPLETED'
            AND new_password_encrypted IS NOT NULL
            AND (windows_update_status IS NULL OR windows_update_status IN ('FAILED', 'PENDING'))
            AND (expires_at IS NULL OR expires_at > NOW())
        `;
        
        const connection = await this.pool.getConnection();
        try {
            const [rows] = await connection.execute(sql);
            return rows[0]?.count || 0;
        } finally {
            connection.release();
        }
    }

    /**
     * Update request status from AD server
     * Called by the AD-connected server after attempting Windows password update
     * @param {number} requestId - Request ID
     * @param {string} newStatus - New status: IN_PROGRESS, SUCCESS, FAILED
     * @param {Object} options - Additional options
     * @returns {Promise<Object>} Updated request object
     */
    async updateRequestStatusFromAD(requestId, newStatus, options = {}) {
        const validStatuses = ['IN_PROGRESS', 'SUCCESS', 'FAILED'];
        if (!validStatuses.includes(newStatus)) {
            throw new Error(`Invalid status. Must be one of: ${validStatuses.join(', ')}`);
        }

        const finalStatus = newStatus === 'SUCCESS' ? 'COMPLETED' : (newStatus === 'FAILED' ? 'FAILED' : 'IN_PROGRESS');

        // Get current request to log status transition
        const currentRequest = await this.getRequest(requestId);
        if (!currentRequest) {
            throw new Error('Request not found');
        }

        const statusBefore = currentRequest.status;

        // Allow updates if windows_update_status is PENDING or FAILED
        // This allows AD server to report on newly verified requests (status=VERIFIED)
        // AND also report on completed requests (status=COMPLETED) when user set password
        // AND also retry after failures (windows_update_status=FAILED)
        const sql = `
            UPDATE password_reset_requests 
            SET windows_update_status = ?,
                windows_update_response = ?,
                windows_update_attempted_at = ?,
                status = ?,
                updated_at = NOW()
            WHERE id = ? 
              AND windows_update_status IN ('PENDING', 'FAILED')
        `;
        
        const connection = await this.pool.getConnection();
        try {
            const result = await connection.execute(sql, [
                newStatus,
                options.response || null,
                new Date(),
                finalStatus,
                requestId
            ]);

            if (result[0].affectedRows === 0) {
                throw new Error('Request not found or windows_update_status is not PENDING or FAILED. Only requests waiting for AD update can be updated.');
            }

            await this.logAudit(connection, requestId, 'update_status_from_ad', statusBefore, finalStatus, {
                windowsStatus: newStatus,
                response: options.response,
                adServer: options.adServer || null
            });

            const updated = await this.getRequest(requestId);
            return updated;
        } finally {
            connection.release();
        }
    }
}

module.exports = PasswordResetService;
