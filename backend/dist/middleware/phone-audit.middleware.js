"use strict";
/**
 * Phone Number Access Audit Middleware
 *
 * Tracks all access to phone number fields
 * Integrates with Express to log every request that touches PII
 */
Object.defineProperty(exports, "__esModule", { value: true });
exports.AUDIT_TABLE_MIGRATION = exports.__test__ = exports.PhoneAccessAuditLogger = void 0;
exports.createPhoneAuditMiddleware = createPhoneAuditMiddleware;
exports.setupPhoneAudit = setupPhoneAudit;
/**
 * Audit logger for phone number access
 */
class PhoneAccessAuditLogger {
    static db; // Injected database connection
    /**
     * Initialize the audit logger with database connection
     */
    static initialize(database) {
        this.db = database;
        console.log('[AUDIT] Phone access audit logger initialized');
    }
    /**
     * Log a phone number access event
     */
    static async log(entry) {
        if (!this.db) {
            console.error('[AUDIT] Database not initialized');
            return;
        }
        try {
            await this.db.execute(`INSERT INTO phone_access_audit 
         (user_id, action, target_user_id, masked_phone, ip_address, user_agent, 
          endpoint, request_body_preview, response_code, timestamp, risk_level)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, [
                entry.user_id,
                entry.action,
                entry.target_user_id || null,
                entry.masked_phone || null,
                entry.ip_address,
                entry.user_agent,
                entry.endpoint,
                entry.request_body_preview || null,
                entry.response_code || null,
                entry.timestamp,
                entry.risk_level,
            ]);
            // If high risk, also log to security alerts
            if (entry.risk_level === 'high' || entry.risk_level === 'critical') {
                await this.notifySecurityTeam(entry);
            }
        }
        catch (error) {
            console.error('[AUDIT] Failed to log phone access:', error);
        }
    }
    /**
     * Query audit logs
     */
    static async queryLogs(filters) {
        let query = 'SELECT * FROM phone_access_audit WHERE 1=1';
        const params = [];
        if (filters.userId) {
            query += ' AND user_id = ?';
            params.push(filters.userId);
        }
        if (filters.action) {
            query += ' AND action = ?';
            params.push(filters.action);
        }
        if (filters.startDate) {
            query += ' AND timestamp >= ?';
            params.push(filters.startDate);
        }
        if (filters.endDate) {
            query += ' AND timestamp <= ?';
            params.push(filters.endDate);
        }
        if (filters.riskLevel) {
            query += ' AND risk_level = ?';
            params.push(filters.riskLevel);
        }
        query += ' ORDER BY timestamp DESC';
        if (filters.limit) {
            query += ' LIMIT ?';
            params.push(filters.limit);
        }
        return await this.db.execute(query, params);
    }
    /**
     * Alert security team of suspicious activity
     */
    static async notifySecurityTeam(entry) {
        console.error('[ALERT] High-risk phone number access detected:', {
            user: entry.user_id,
            action: entry.action,
            risk: entry.risk_level,
            timestamp: entry.timestamp,
        });
        // TODO: Send Slack/email alert to security team
        // TODO: Create ticket in security incident management system
    }
}
exports.PhoneAccessAuditLogger = PhoneAccessAuditLogger;
/**
 * Express middleware to detect and log phone number access
 *
 * Usage:
 *   app.use(createPhoneAuditMiddleware());
 */
function createPhoneAuditMiddleware() {
    return async (req, res, next) => {
        const originalSend = res.send;
        // Intercept response to check if it contains phone data
        res.send = function (data) {
            // Parse response body
            let responseBody;
            try {
                if (typeof data === 'string') {
                    responseBody = JSON.parse(data);
                }
                else {
                    responseBody = data;
                }
            }
            catch (e) {
                responseBody = null;
            }
            // Check if response contains phone numbers
            const hasPhone = containsPhoneData(responseBody);
            const action = detectPhoneAction(req.method, req.path);
            if (hasPhone && action) {
                const entry = {
                    user_id: resolveAuditUserId(req),
                    action: action,
                    target_user_id: extractTargetUserId(req),
                    masked_phone: extractMaskedPhone(responseBody),
                    ip_address: getClientIp(req),
                    user_agent: req.get('user-agent') || 'unknown',
                    endpoint: req.path,
                    request_body_preview: previewRequestBody(req.body),
                    response_code: res.statusCode,
                    timestamp: new Date(),
                    risk_level: assessRiskLevel(req, action),
                };
                PhoneAccessAuditLogger.log(entry);
            }
            // Send response
            return originalSend.call(this, data);
        };
        next();
    };
}
function resolveAuditUserId(req) {
    const userReq = req;
    return String(userReq.authUser ||
        userReq.resolvedUser ||
        userReq.user?.id ||
        'anonymous');
}
/**
 * Detect if response contains phone number data
 */
function containsPhoneData(data) {
    if (!data)
        return false;
    const str = JSON.stringify(data).toLowerCase();
    return (str.includes('phone') ||
        str.includes('contact') ||
        str.includes('number') ||
        /0[234589]\d{8}/.test(str) // Israeli phone pattern
    );
}
/**
 * Detect what action is being performed
 */
function detectPhoneAction(method, path) {
    path = path.toLowerCase();
    if (method === 'GET') {
        if (path.includes('export') || path.includes('download'))
            return 'EXPORT';
        if (path.includes('user') || path.includes('profile'))
            return 'VIEW';
    }
    if (method === 'POST') {
        if (path.includes('verify'))
            return 'VERIFY';
        if (path.includes('send') && (path.includes('sms') || path.includes('notification')))
            return 'SMS_SEND';
    }
    if (method === 'PUT' || method === 'PATCH') {
        if (path.includes('phone'))
            return 'UPDATE';
    }
    return null;
}
/**
 * Extract target user ID from request
 */
function extractTargetUserId(req) {
    // Try URL params
    const userId = req.params.userId;
    if (userId)
        return userId;
    const id = req.params.id;
    if (id)
        return id;
    // Try body
    const body = req.body;
    if (body?.userId)
        return body.userId;
    if (body?.id)
        return body.id;
    return undefined;
}
/**
 * Extract masked phone from response
 */
function extractMaskedPhone(data) {
    if (!data)
        return undefined;
    // Check for phone_masked field
    if (data.phone_masked)
        return data.phone_masked;
    if (data.maskedPhone)
        return data.maskedPhone;
    // Check in nested structures
    if (data.user?.phone_masked)
        return data.user.phone_masked;
    if (Array.isArray(data)) {
        const phones = data
            .map((item) => item.phone_masked || item.maskedPhone)
            .filter(Boolean);
        if (phones.length > 0)
            return `${phones.length} records`;
    }
    return undefined;
}
/**
 * Get client IP address from request
 */
function getClientIp(req) {
    return (req.headers['x-forwarded-for']?.split(',')[0] ||
        req.socket?.remoteAddress ||
        'unknown');
}
/**
 * Create preview of request body (without sensitive data)
 */
function previewRequestBody(body) {
    if (!body)
        return undefined;
    const sanitized = JSON.stringify(body, (key, value) => {
        if (/(phone|password|token|auth|secret|birth|year|email|user|identity|address|ssn)/i.test(key)) {
            return '***';
        }
        return value;
    });
    // Truncate to 200 chars
    if (sanitized.length > 200) {
        return sanitized.substring(0, 200) + '...';
    }
    return sanitized;
}
exports.__test__ = {
    previewRequestBody,
    resolveAuditUserId
};
/**
 * Assess risk level based on context
 */
function assessRiskLevel(req, action) {
    const userReq = req;
    // CRITICAL: Exporting many records
    if (action === 'EXPORT')
        return 'critical';
    // HIGH: Accessing other users' data without admin role
    if (action === 'VIEW' && userReq.user?.role !== 'admin') {
        const targetId = req.params.userId || req.params.id;
        if (userReq.user?.id !== targetId) {
            return 'high';
        }
    }
    // MEDIUM: Updating phone number
    if (action === 'UPDATE')
        return 'medium';
    // LOW: Viewing own phone or verifying
    const targetId = req.params.userId || req.params.id;
    if (action === 'VIEW' && userReq.user?.id === targetId)
        return 'low';
    return 'low';
}
/**
 * Create audit table (migration script)
 */
exports.AUDIT_TABLE_MIGRATION = `
  CREATE TABLE IF NOT EXISTS phone_access_audit (
    id INT AUTO_INCREMENT PRIMARY KEY,
    user_id VARCHAR(255) NOT NULL,
    action VARCHAR(50) NOT NULL,
    target_user_id VARCHAR(255),
    masked_phone VARCHAR(20),
    ip_address VARCHAR(45),
    user_agent TEXT,
    endpoint VARCHAR(255),
    request_body_preview TEXT,
    response_code INT,
    risk_level ENUM('low', 'medium', 'high', 'critical'),
    timestamp DATETIME DEFAULT CURRENT_TIMESTAMP,
    
    INDEX idx_user_id (user_id),
    INDEX idx_timestamp (timestamp),
    INDEX idx_action (action),
    INDEX idx_risk_level (risk_level)
  );
`;
/**
 * Example Express setup
 */
function setupPhoneAudit(app, database) {
    // Initialize audit logger with database connection
    PhoneAccessAuditLogger.initialize(database);
    // Add middleware to all routes
    app.use(createPhoneAuditMiddleware());
    // Admin endpoint to view audit logs
    app.get('/admin/audit/phone-access', async (req, res) => {
        const userReq = req;
        if (userReq.user?.role !== 'admin') {
            return res.status(403).json({ error: 'Forbidden' });
        }
        const logs = await PhoneAccessAuditLogger.queryLogs({
            startDate: new Date(Date.now() - 7 * 24 * 60 * 60 * 1000), // Last 7 days
            limit: 100,
        });
        res.json(logs);
    });
    // Alert endpoint for suspicious activity
    app.get('/admin/audit/alerts', async (req, res) => {
        const userReq = req;
        if (userReq.user?.role !== 'admin') {
            return res.status(403).json({ error: 'Forbidden' });
        }
        const logs = await PhoneAccessAuditLogger.queryLogs({
            riskLevel: 'critical',
            startDate: new Date(Date.now() - 24 * 60 * 60 * 1000), // Last 24 hours
        });
        res.json(logs);
    });
}
