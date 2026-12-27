/**
 * Phone Number Access Audit Middleware
 *
 * Tracks all access to phone number fields
 * Integrates with Express to log every request that touches PII
 */

import { Request, Response, NextFunction, Application } from 'express';

/**
 * Interface for audit log entries
 */
export interface PhoneAccessAuditLog {
  id?: number;
  user_id: string;
  action: string;  // 'VIEW', 'EXPORT', 'VERIFY', 'UPDATE'
  target_user_id?: string;
  masked_phone?: string;
  ip_address: string;
  user_agent: string;
  endpoint: string;
  request_body_preview?: string;
  response_code?: number;
  timestamp: Date;
  risk_level: 'low' | 'medium' | 'high' | 'critical';
}

/**
 * Audit logger for phone number access
 */
export class PhoneAccessAuditLogger {
  private static db: any;  // Injected database connection

  /**
   * Initialize the audit logger with database connection
   */
  static initialize(database: any) {
    this.db = database;
    console.log('[AUDIT] Phone access audit logger initialized');
  }

  /**
   * Log a phone number access event
   */
  static async log(entry: PhoneAccessAuditLog) {
    if (!this.db) {
      console.error('[AUDIT] Database not initialized');
      return;
    }

    try {
      await this.db.execute(
        `INSERT INTO phone_access_audit 
         (user_id, action, target_user_id, masked_phone, ip_address, user_agent, 
          endpoint, request_body_preview, response_code, timestamp, risk_level)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
        [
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
        ]
      );

      // If high risk, also log to security alerts
      if (entry.risk_level === 'high' || entry.risk_level === 'critical') {
        await this.notifySecurityTeam(entry);
      }
    } catch (error) {
      console.error('[AUDIT] Failed to log phone access:', error);
    }
  }

  /**
   * Query audit logs
   */
  static async queryLogs(filters: {
    userId?: string;
    action?: string;
    startDate?: Date;
    endDate?: Date;
    riskLevel?: string;
    limit?: number;
  }) {
    let query = 'SELECT * FROM phone_access_audit WHERE 1=1';
    const params: any[] = [];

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
  private static async notifySecurityTeam(entry: PhoneAccessAuditLog) {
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

/**
 * Express middleware to detect and log phone number access
 *
 * Usage:
 *   app.use(createPhoneAuditMiddleware());
 */
export function createPhoneAuditMiddleware() {
  return async (req: Request, res: Response, next: NextFunction) => {
    const originalSend = res.send;

    // Intercept response to check if it contains phone data
    res.send = function(data: any) {
      // Parse response body
      let responseBody: any;
      try {
        if (typeof data === 'string') {
          responseBody = JSON.parse(data);
        } else {
          responseBody = data;
        }
      } catch (e) {
        responseBody = null;
      }

      // Check if response contains phone numbers
      const hasPhone = containsPhoneData(responseBody);
      const action = detectPhoneAction(req.method, req.path);

      if (hasPhone && action) {
        const entry: PhoneAccessAuditLog = {
          user_id: resolveAuditUserId(req),
          action: action,
          target_user_id: extractTargetUserId(req),
          masked_phone: extractMaskedPhone(responseBody),
          ip_address: getClientIp(req),
          user_agent: req.get('user-agent') || 'unknown',
          endpoint: req.path,
          request_body_preview: previewRequestBody((req as any).body),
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

function resolveAuditUserId(req: Request): string {
  const userReq = req as any;
  return String(
    userReq.authUser ||
    userReq.resolvedUser ||
    userReq.user?.id ||
    'anonymous'
  );
}

/**
 * Detect if response contains phone number data
 */
function containsPhoneData(data: any): boolean {
  if (!data) return false;

  const str = JSON.stringify(data).toLowerCase();
  return (
    str.includes('phone') ||
    str.includes('contact') ||
    str.includes('number') ||
    /0[234589]\d{8}/.test(str)  // Israeli phone pattern
  );
}

/**
 * Detect what action is being performed
 */
function detectPhoneAction(method: string, path: string): string | null {
  path = path.toLowerCase();

  if (method === 'GET') {
    if (path.includes('export') || path.includes('download')) return 'EXPORT';
    if (path.includes('user') || path.includes('profile')) return 'VIEW';
  }

  if (method === 'POST') {
    if (path.includes('verify')) return 'VERIFY';
    if (path.includes('send') && (path.includes('sms') || path.includes('notification'))) 
      return 'SMS_SEND';
  }

  if (method === 'PUT' || method === 'PATCH') {
    if (path.includes('phone')) return 'UPDATE';
  }

  return null;
}

/**
 * Extract target user ID from request
 */
function extractTargetUserId(req: Request): string | undefined {
  // Try URL params
  const userId = (req.params.userId as string);
  if (userId) return userId;
  
  const id = (req.params.id as string);
  if (id) return id;

  // Try body
  const body = (req as any).body;
  if (body?.userId) return body.userId;
  if (body?.id) return body.id;

  return undefined;
}

/**
 * Extract masked phone from response
 */
function extractMaskedPhone(data: any): string | undefined {
  if (!data) return undefined;

  // Check for phone_masked field
  if (data.phone_masked) return data.phone_masked;
  if (data.maskedPhone) return data.maskedPhone;

  // Check in nested structures
  if (data.user?.phone_masked) return data.user.phone_masked;
  if (Array.isArray(data)) {
    const phones = data
      .map((item: any) => item.phone_masked || item.maskedPhone)
      .filter(Boolean);
    if (phones.length > 0) return `${phones.length} records`;
  }

  return undefined;
}

/**
 * Get client IP address from request
 */
function getClientIp(req: Request): string {
  return (
    (req.headers['x-forwarded-for'] as string)?.split(',')[0] ||
    req.socket?.remoteAddress ||
    'unknown'
  );
}

/**
 * Create preview of request body (without sensitive data)
 */
function previewRequestBody(body: any): string | undefined {
  if (!body) return undefined;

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

export const __test__ = {
  previewRequestBody,
  resolveAuditUserId
};

/**
 * Assess risk level based on context
 */
function assessRiskLevel(
  req: Request,
  action: string
): 'low' | 'medium' | 'high' | 'critical' {
  const userReq = (req as any);
  
  // CRITICAL: Exporting many records
  if (action === 'EXPORT') return 'critical';

  // HIGH: Accessing other users' data without admin role
  if (action === 'VIEW' && userReq.user?.role !== 'admin') {
    const targetId = (req.params.userId as string) || (req.params.id as string);
    if (userReq.user?.id !== targetId) {
      return 'high';
    }
  }

  // MEDIUM: Updating phone number
  if (action === 'UPDATE') return 'medium';

  // LOW: Viewing own phone or verifying
  const targetId = (req.params.userId as string) || (req.params.id as string);
  if (action === 'VIEW' && userReq.user?.id === targetId) 
    return 'low';

  return 'low';
}

/**
 * Create audit table (migration script)
 */
export const AUDIT_TABLE_MIGRATION = `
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
export function setupPhoneAudit(app: Application, database: any) {
  // Initialize audit logger with database connection
  PhoneAccessAuditLogger.initialize(database);

  // Add middleware to all routes
  app.use(createPhoneAuditMiddleware());

  // Admin endpoint to view audit logs
  app.get('/admin/audit/phone-access', async (req: Request, res: Response) => {
    const userReq = (req as any);
    if (userReq.user?.role !== 'admin') {
      return res.status(403).json({ error: 'Forbidden' });
    }

    const logs = await PhoneAccessAuditLogger.queryLogs({
      startDate: new Date(Date.now() - 7 * 24 * 60 * 60 * 1000),  // Last 7 days
      limit: 100,
    });

    res.json(logs);
  });

  // Alert endpoint for suspicious activity
  app.get('/admin/audit/alerts', async (req: Request, res: Response) => {
    const userReq = (req as any);
    if (userReq.user?.role !== 'admin') {
      return res.status(403).json({ error: 'Forbidden' });
    }

    const logs = await PhoneAccessAuditLogger.queryLogs({
      riskLevel: 'critical',
      startDate: new Date(Date.now() - 24 * 60 * 60 * 1000),  // Last 24 hours
    });

    res.json(logs);
  });
}
