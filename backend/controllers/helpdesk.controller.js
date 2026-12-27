const mysql = require('mysql2/promise');
const { rateLimit } = require('express-rate-limit');
const { getMysqlTlsOptions } = require('../utils/mysql-tls-options');
const { getRateLimitIpKey } = require('../utils/rate-limit-ip-key');
const {
    getDepartmentAllowedUsersWithRoles,
    setDepartmentPermissionsWithRoles,
    getUserPermittedDepartmentsWithRole
} = require('../services/helpdesk-permissions.service');
const { createItHelpdeskAgentController } = require('./it-helpdesk-agent.controller');
const { registerReadRoute, registerReadRouteWithPostAlias } = require('../utils/read-route');

function toTrimmedString(value) {
    return String(value === null || value === undefined ? '' : value).trim();
}

function decodeQueryText(value) {
    const normalized = toTrimmedString(value);
    if (!normalized || !normalized.includes('%')) return normalized;
    try {
        return toTrimmedString(decodeURIComponent(normalized));
    } catch {
        return normalized;
    }
}

function toPositiveInteger(value, fallbackValue) {
    const parsed = Number(value);
    if (!Number.isFinite(parsed) || parsed <= 0) return fallbackValue;
    return Math.floor(parsed);
}

function toBoolean(value) {
    if (value === true || value === 1) return true;
    const normalized = toTrimmedString(value).toLowerCase();
    return normalized === 'true' || normalized === '1' || normalized === 'yes' || normalized === 'on';
}

function normalizeHelpdeskUserStatus(value) {
    if (value === true || value === 1) return 'Active';
    if (value === false || value === 0) return 'Inactive';
    const normalized = toTrimmedString(value).toLowerCase();
    if (!normalized) return 'Active';
    if (['1', 'active', 'פעיל', 'פעילה', 'enabled', 'true', 'yes', 'on'].includes(normalized)) {
        return 'Active';
    }
    if (['0', 'inactive', 'לא פעיל', 'לא פעילה', 'disabled', 'false', 'no', 'off'].includes(normalized)) {
        return 'Inactive';
    }
    return 'Inactive';
}

function normalizeHelpdeskStatusKey(value) {
    const raw = toTrimmedString(value).toLowerCase();
    if (!raw) return '';
    let result = '';
    let previousUnderscore = false;
    for (let i = 0; i < raw.length && result.length < 64; i++) {
        const ch = raw[i];
        const code = ch.charCodeAt(0);
        const isLetter = code >= 97 && code <= 122;
        const isNumber = code >= 48 && code <= 57;
        if (isLetter || isNumber) {
            result += ch;
            previousUnderscore = false;
            continue;
        }
        if ((ch === '_' || ch === '-' || ch === ' ') && result.length > 0 && !previousUnderscore) {
            result += '_';
            previousUnderscore = true;
        }
    }
    let start = 0;
    let end = result.length;
    while (start < end && result[start] === '_') start += 1;
    while (end > start && result[end - 1] === '_') end -= 1;
    return result.slice(start, end);
}

function normalizeHelpdeskStatusColor(value) {
    const raw = toTrimmedString(value);
    if (!raw) return null;
    const normalized = raw.startsWith('#') ? raw.toUpperCase() : `#${raw.toUpperCase()}`;
    return /^#[0-9A-F]{6}$/.test(normalized) ? normalized : null;
}

function cloneDefaultHelpdeskTicketStatuses() {
    return DEFAULT_HELPDESK_TICKET_STATUSES.map((status) => ({ ...status }));
}

function normalizeHelpdeskTicketStatuses(rawStatuses) {
    if (!Array.isArray(rawStatuses) || rawStatuses.length === 0) {
        return cloneDefaultHelpdeskTicketStatuses();
    }
    const normalizedStatuses = [];
    const seenKeys = new Set();
    for (let i = 0; i < rawStatuses.length && normalizedStatuses.length < 50; i++) {
        const entry = rawStatuses[i];
        if (!entry || typeof entry !== 'object') continue;
        const key = normalizeHelpdeskStatusKey(
            entry.key || entry.statusKey || entry.status_key || entry.name || entry.status
        );
        const label = toTrimmedString(
            entry.label || entry.displayLabel || entry.display_label || key
        ).slice(0, 120);
        if (!key || !label) {
            throw new Error('כל סטטוס חייב לכלול מזהה ושם תצוגה');
        }
        if (seenKeys.has(key)) {
            throw new Error(`סטטוס כפול אינו תקין: ${key}`);
        }
        seenKeys.add(key);
        normalizedStatuses.push({
            id: toPositiveInteger(entry.id, null),
            key,
            label,
            colorHex: normalizeHelpdeskStatusColor(entry.colorHex || entry.color_hex || entry.color) || '#757575',
            sortOrder: toNonNegativeInteger(entry.sortOrder ?? entry.sort_order, normalizedStatuses.length),
            isTerminal: toBoolean(entry.isTerminal ?? entry.is_terminal),
            isDefault: toBoolean(entry.isDefault ?? entry.is_default)
        });
    }
    if (normalizedStatuses.length === 0) {
        return cloneDefaultHelpdeskTicketStatuses();
    }
    let defaultAssigned = false;
    for (const status of normalizedStatuses) {
        if (status.isDefault && !defaultAssigned) {
            defaultAssigned = true;
        } else {
            status.isDefault = false;
        }
    }
    if (!defaultAssigned) {
        const firstNonTerminal = normalizedStatuses.find((status) => !status.isTerminal);
        (firstNonTerminal || normalizedStatuses[0]).isDefault = true;
    }
    normalizedStatuses.sort((a, b) => {
        if (a.sortOrder !== b.sortOrder) return a.sortOrder - b.sortOrder;
        return a.key.localeCompare(b.key);
    });
    return normalizedStatuses;
}

function mapHelpdeskTicketStatusRow(row) {
    return {
        id: row.id,
        key: toTrimmedString(row.status_key || row.key || row.status),
        label: toTrimmedString(row.display_label || row.label || row.status_key || row.status),
        colorHex: normalizeHelpdeskStatusColor(row.color_hex || row.colorHex || row.color) || '#757575',
        sortOrder: toNonNegativeInteger(row.sort_order, 0),
        isTerminal: Boolean(row.is_terminal),
        isDefault: Boolean(row.is_default)
    };
}

function toNonNegativeInteger(value, fallbackValue) {
    const parsed = Number(value);
    if (!Number.isFinite(parsed) || parsed < 0) return fallbackValue;
    return Math.floor(parsed);
}

const VALID_ROLES = ['Admin', 'Editor', 'Viewer'];
const VALID_FORM_FIELD_TYPES = new Set(['input', 'textarea', 'radio', 'select']);
const VALID_INPUT_TYPES = new Set(['text', 'tel', 'number']);
const DEFAULT_INITIAL_FORM_VISIBILITY = Object.freeze({
    title: true,
    description: true,
    location: true,
    phone: true,
    priority: true,
    attachment: true
});
const DEFAULT_DEPARTMENTS = [
    { name: 'מערכות מידע', icon: 'computer' },
    { name: 'אחזקה',       icon: 'build' },
    { name: 'בית מרקחת',   icon: 'local_pharmacy' },
    { name: 'הנדסה רפואית', icon: 'biotech' }
];
const DEFAULT_HELPDESK_TICKET_STATUSES = Object.freeze([
    { key: 'open', label: 'פתוחה', colorHex: '#2E7D32', sortOrder: 0, isTerminal: false, isDefault: true },
    { key: 'in_progress', label: 'בטיפול', colorHex: '#E65100', sortOrder: 1, isTerminal: false, isDefault: false },
    { key: 'resolved', label: 'טופלה', colorHex: '#1565C0', sortOrder: 2, isTerminal: true, isDefault: false },
    { key: 'closed', label: 'סגורה', colorHex: '#757575', sortOrder: 3, isTerminal: true, isDefault: false }
]);

// Simple rate limiting store (per-user, in-memory)
const helpdeskRateLimitStore = new Map();

function isUnknownColumnError(err, columnName) {
    if (!err || err.errno !== 1054) return false;
    const message = toTrimmedString(err.sqlMessage || err.message || '').toLowerCase();
    return message.includes(`'${String(columnName || '').toLowerCase()}'`);
}

function isMissingHelpdeskUsersStatusColumnError(err) {
    return isUnknownColumnError(err, 'status');
}

async function tryAddHelpdeskUsersStatusColumn(pool) {
    try {
        await ensureHelpdeskUsersStatusColumn(pool);
        return true;
    } catch (err) {
        return false;
    }
}

async function ensureHelpdeskUsersStatusColumn(pool) {
    const [columns] = await pool.query('SHOW COLUMNS FROM `helpdesk_users`');
    const statusColumn = columns.find((column) =>
        toTrimmedString(column.Field || column.field).toLowerCase() === 'status'
    );

    if (!statusColumn) {
        await pool.execute(
            "ALTER TABLE `helpdesk_users` ADD COLUMN `status` VARCHAR(16) NOT NULL DEFAULT 'Active' AFTER `department`"
        );
        return;
    }

    const type = toTrimmedString(statusColumn.Type || statusColumn.type).toLowerCase();
    const varcharLength = /^varchar\((\d+)\)/.exec(type);
    if (varcharLength && Number(varcharLength[1]) >= 16) return;
    if (type === 'text' || type === 'mediumtext' || type === 'longtext') return;

    await pool.execute(
        "UPDATE `helpdesk_users` SET `status` = 'Active' WHERE `status` IS NULL"
    );
    await pool.execute(
        "ALTER TABLE `helpdesk_users` MODIFY COLUMN `status` VARCHAR(16) NOT NULL DEFAULT 'Active'"
    );
}

function parseJsonObject(value, fallbackValue = null) {
    if (value === null || value === undefined || value === '') return fallbackValue;
    if (typeof value === 'object') return value;
    try {
        return JSON.parse(String(value));
    } catch {
        return fallbackValue;
    }
}

function sanitizeTicketFormOptions(options) {
    if (!Array.isArray(options)) return [];
    const seen = new Set();
    const sanitized = [];
    for (const option of options) {
        const normalized = toTrimmedString(option);
        if (!normalized) continue;
        const key = normalized.toLowerCase();
        if (seen.has(key)) continue;
        seen.add(key);
        sanitized.push(normalized);
        if (sanitized.length >= 100) break;
    }
    return sanitized;
}

function sanitizeTicketFormField(rawField) {
    if (!rawField || typeof rawField !== 'object') return null;
    const type = toTrimmedString(rawField.type || '').toLowerCase();
    if (!VALID_FORM_FIELD_TYPES.has(type)) return null;

    const rawId = toTrimmedString(
        rawField.id || rawField.key || rawField.label || rawField.name || 'field'
    ).toLowerCase().slice(0, 256);
    let idCandidate = '';
    let previousUnderscore = false;
    for (let i = 0; i < rawId.length && idCandidate.length < 64; i++) {
        const ch = rawId[i];
        const code = ch.charCodeAt(0);
        const isLetter = code >= 97 && code <= 122;
        const isNumber = code >= 48 && code <= 57;
        const isDash = ch === '-';
        if (isLetter || isNumber || isDash) {
            idCandidate += ch;
            previousUnderscore = false;
            continue;
        }
        if (!previousUnderscore && idCandidate.length > 0) {
            idCandidate += '_';
            previousUnderscore = true;
        }
    }
    if (idCandidate.endsWith('_')) {
        idCandidate = idCandidate.slice(0, -1);
    }
    if (!idCandidate) return null;

    const label = toTrimmedString(rawField.label || rawField.name || idCandidate).slice(0, 120);
    if (!label) return null;

    const inputTypeCandidate = toTrimmedString(rawField.inputType || rawField.input_type || 'text').toLowerCase();
    const inputType = VALID_INPUT_TYPES.has(inputTypeCandidate) ? inputTypeCandidate : 'text';
    const required = Boolean(rawField.required);
    const initialValue = toTrimmedString(rawField.initialValue || rawField.initial_value || '').slice(0, 500);
    const placeholder = toTrimmedString(rawField.placeholder || '').slice(0, 160);

    const field = {
        id: idCandidate,
        type,
        label,
        required,
        initialValue
    };
    if (placeholder) {
        field.placeholder = placeholder;
    }
    if (type === 'input') {
        field.inputType = inputType;
    }
    if (type === 'radio' || type === 'select') {
        field.options = sanitizeTicketFormOptions(rawField.options);
    }
    return field;
}

function sanitizeInitialFormVisibility(rawVisibility) {
    if (!rawVisibility || typeof rawVisibility !== 'object' || Array.isArray(rawVisibility)) {
        return { ...DEFAULT_INITIAL_FORM_VISIBILITY };
    }
    return {
        title: rawVisibility.title !== false,
        description: rawVisibility.description !== false,
        location: rawVisibility.location !== false,
        phone: rawVisibility.phone !== false,
        priority: rawVisibility.priority !== false,
        attachment: rawVisibility.attachment !== false
    };
}

function parseDepartmentTicketFormConfigDetails(rawConfig) {
    const parsed = parseJsonObject(rawConfig, rawConfig);
    const fieldsSource = Array.isArray(parsed)
        ? parsed
        : (parsed && Array.isArray(parsed.fields) ? parsed.fields : []);
    const initialFormSource = parsed && typeof parsed === 'object' && !Array.isArray(parsed)
        ? (parsed.initialForm || parsed.initial_form || null)
        : null;
    const fields = [];
    const usedIds = new Set();
    for (let i = 0; i < fieldsSource.length && fields.length < 50; i++) {
        const field = sanitizeTicketFormField(fieldsSource[i]);
        if (!field) continue;
        if (usedIds.has(field.id)) continue;
        usedIds.add(field.id);
        fields.push(field);
    }
    return {
        fields,
        initialForm: sanitizeInitialFormVisibility(initialFormSource)
    };
}

function parseDepartmentTicketFormConfig(rawConfig) {
    return parseDepartmentTicketFormConfigDetails(rawConfig).fields;
}

function parseDepartmentInitialFormVisibility(rawConfig) {
    return parseDepartmentTicketFormConfigDetails(rawConfig).initialForm;
}

function serializeDepartmentTicketFormConfig(fields, initialForm) {
    return JSON.stringify({
        fields: Array.isArray(fields) ? fields : [],
        initialForm: sanitizeInitialFormVisibility(initialForm)
    });
}

function parseTicketCustomFields(raw) {
    const parsed = parseJsonObject(raw, raw);
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return {};
    return parsed;
}

function validateAndNormalizeTicketCustomFields(formFields, customFieldsInput) {
    const customFields = customFieldsInput && typeof customFieldsInput === 'object' && !Array.isArray(customFieldsInput)
        ? customFieldsInput
        : {};
    const normalized = {};
    for (const field of formFields) {
        const rawValue = customFields[field.id];
        const value = toTrimmedString(rawValue === null || rawValue === undefined ? '' : rawValue);
        if (!value) {
            if (field.required) {
                return { ok: false, message: `יש להזין ערך בשדה ${field.label}` };
            }
            continue;
        }
        if (field.type === 'input' && field.inputType === 'number') {
            const parsedNumber = Number(value);
            if (!Number.isFinite(parsedNumber)) {
                return { ok: false, message: `השדה ${field.label} חייב להכיל מספר` };
            }
            normalized[field.id] = parsedNumber;
            continue;
        }
        if (field.type === 'radio' || field.type === 'select') {
            const options = Array.isArray(field.options) ? field.options : [];
            if (options.length > 0 && !options.includes(value)) {
                return { ok: false, message: `הערך בשדה ${field.label} אינו תקין` };
            }
        }
        normalized[field.id] = value;
    }
    return { ok: true, data: normalized };
}

function consumeHelpdeskRateLimit(user, maxAttempts, windowMs) {
    const now = Date.now();
    const key = toTrimmedString(user).toLowerCase();
    if (!key) return { allowed: true };

    const existing = Array.isArray(helpdeskRateLimitStore.get(key)) ? helpdeskRateLimitStore.get(key) : [];
    const threshold = now - windowMs;
    const recent = existing.filter((ts) => Number.isFinite(ts) && ts > threshold);

    if (recent.length >= maxAttempts) {
        helpdeskRateLimitStore.set(key, recent);
        return { allowed: false };
    }

    recent.push(now);
    helpdeskRateLimitStore.set(key, recent);
    return { allowed: true };
}

function createHelpdeskPool(env = {}) {
    const host = toTrimmedString(env.LOGS_DB_HOST || env.MYSQL_HOST || env.DB_HOST || '127.0.0.1');
    const password = toTrimmedString(env.LOGS_DB_PASSWORD || env.MYSQL_PASSWORD || env.DB_PASSWORD);
    if (!password) {
        throw new Error('LOGS_DB_PASSWORD (or MYSQL_PASSWORD/DB_PASSWORD) must be configured for the Helpdesk database');
    }
    return mysql.createPool({
        host,
        port: toPositiveInteger(env.LOGS_DB_PORT || env.MYSQL_PORT || env.DB_PORT, 3306),
        user: toTrimmedString(env.LOGS_DB_USER || env.MYSQL_USER || env.DB_USER || 'jmassalh_subscribes'),
        password,
        database: toTrimmedString(env.LOGS_DB_NAME || env.MYSQL_DATABASE || env.DB_NAME || 'jmassalh_subscribes'),
        connectionLimit: 5,
        charset: 'utf8mb4',
        ...getMysqlTlsOptions(env, host)
    });
}

async function ensureHelpdeskTables(pool) {
    // Each CREATE TABLE is wrapped in its own try/catch so that a failure in
    // one table (e.g. a FK constraint issue on a first-time install) does not
    // prevent the remaining tables from being created.  MySQL error 1050
    // (ER_TABLE_EXISTS_ERROR) is silently ignored because CREATE TABLE IF NOT
    // EXISTS normally suppresses it, but some MySQL-compatible servers return
    // it anyway.
    async function safeCreateTable(sql, label) {
        try {
            await pool.execute(sql);
        } catch (err) {
            if (err && err.errno === 1050) return; // table already exists — ignore
            console.error(`[HELPDESK] Failed to create table ${label}:`, err && err.message ? err.message : err);
        }
    }

    await safeCreateTable(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_tickets\` (
            \`id\` INT UNSIGNED NOT NULL AUTO_INCREMENT,
            \`creator_username\` VARCHAR(64) NOT NULL,
            \`department\` VARCHAR(64) NOT NULL,
            \`title\` VARCHAR(255) NOT NULL,
            \`description\` TEXT NOT NULL,
            \`location\` VARCHAR(255) NULL DEFAULT NULL,
            \`phone\` VARCHAR(32) NULL DEFAULT NULL,
            \`attachment_url\` VARCHAR(512) NULL DEFAULT NULL,
            \`custom_fields_json\` LONGTEXT NULL,
            \`status\` VARCHAR(32) NOT NULL DEFAULT 'open',
            \`handler_username\` VARCHAR(64) NULL DEFAULT NULL,
            \`created_at\` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
            \`updated_at\` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
            PRIMARY KEY (\`id\`),
            INDEX \`idx_creator\` (\`creator_username\`),
            INDEX \`idx_status\` (\`status\`),
            INDEX \`idx_department\` (\`department\`),
            INDEX \`idx_location\` (\`location\`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `, 'helpdesk_tickets');

    // Migration: add location column to existing helpdesk_tickets tables
    try {
        await pool.execute(`ALTER TABLE \`helpdesk_tickets\` ADD COLUMN \`location\` VARCHAR(255) NULL DEFAULT NULL AFTER \`description\``);
    } catch (err) {
        // ER_DUP_FIELDNAME (1060) — column already exists, safe to ignore
        if (!(err && err.errno === 1060)) {
            console.error('[HELPDESK] Migration location column error:', err && err.message ? err.message : err);
        }
    }

    // Migration: add location index
    try {
        await pool.execute(`ALTER TABLE \`helpdesk_tickets\` ADD INDEX \`idx_location\` (\`location\`)`);
    } catch (err) {
        // ER_DUP_KEYNAME (1061) — index already exists, safe to ignore
        if (!(err && err.errno === 1061)) {
            console.error('[HELPDESK] Migration location index error:', err && err.message ? err.message : err);
        }
    }

    // Migration: add phone column to existing helpdesk_tickets tables
    try {
        await pool.execute(`ALTER TABLE \`helpdesk_tickets\` ADD COLUMN \`phone\` VARCHAR(32) NULL DEFAULT NULL AFTER \`location\``);
    } catch (err) {
        // ER_DUP_FIELDNAME (1060) — column already exists, safe to ignore
        if (!(err && err.errno === 1060)) {
            console.error('[HELPDESK] Migration phone column error:', err && err.message ? err.message : err);
        }
    }

    // Migration: add attachment_url column to existing helpdesk_tickets tables
    try {
        await pool.execute(`ALTER TABLE \`helpdesk_tickets\` ADD COLUMN \`attachment_url\` VARCHAR(512) NULL DEFAULT NULL AFTER \`phone\``);
    } catch (err) {
        // ER_DUP_FIELDNAME (1060) — column already exists, safe to ignore
        if (!(err && err.errno === 1060)) {
            console.error('[HELPDESK] Migration ticket attachment_url column error:', err && err.message ? err.message : err);
        }
    }

    // Migration: add custom_fields_json column to existing helpdesk_tickets tables
    try {
        await pool.execute(`ALTER TABLE \`helpdesk_tickets\` ADD COLUMN \`custom_fields_json\` LONGTEXT NULL AFTER \`attachment_url\``);
    } catch (err) {
        // ER_DUP_FIELDNAME (1060) — column already exists, safe to ignore
        if (!(err && err.errno === 1060)) {
            console.error('[HELPDESK] Migration ticket custom_fields_json column error:', err && err.message ? err.message : err);
        }
    }

    await safeCreateTable(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_notes\` (
            \`id\` INT UNSIGNED NOT NULL AUTO_INCREMENT,
            \`ticket_id\` INT UNSIGNED NOT NULL,
            \`author_username\` VARCHAR(64) NOT NULL,
            \`note_text\` TEXT NOT NULL,
            \`attachment_url\` VARCHAR(512) NULL DEFAULT NULL,
            \`created_at\` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (\`id\`),
            INDEX \`idx_ticket\` (\`ticket_id\`),
            CONSTRAINT \`fk_helpdesk_notes_ticket\`
                FOREIGN KEY (\`ticket_id\`) REFERENCES \`helpdesk_tickets\` (\`id\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `, 'helpdesk_notes');

    // Migration: add attachment_url column to existing helpdesk_notes tables
    try {
        await pool.execute(`ALTER TABLE \`helpdesk_notes\` ADD COLUMN \`attachment_url\` VARCHAR(512) NULL DEFAULT NULL AFTER \`note_text\``);
    } catch (err) {
        // ER_DUP_FIELDNAME (1060) — column already exists, safe to ignore
        if (!(err && err.errno === 1060)) {
            console.error('[HELPDESK] Migration attachment_url column error:', err && err.message ? err.message : err);
        }
    }

    await safeCreateTable(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_users\` (
            \`id\` INT UNSIGNED NOT NULL AUTO_INCREMENT,
            \`username\` VARCHAR(64) NOT NULL,
            \`role\` VARCHAR(16) NOT NULL DEFAULT 'Editor',
            \`department\` VARCHAR(64) NOT NULL,
            \`status\` VARCHAR(16) NOT NULL DEFAULT 'Active',
            \`created_at\` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (\`id\`),
            UNIQUE INDEX \`idx_username\` (\`username\`),
            INDEX \`idx_department\` (\`department\`),
            INDEX \`idx_role\` (\`role\`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `, 'helpdesk_users');

    // Add or widen legacy status columns so Active/Inactive fit on existing DBs.
    try {
        await ensureHelpdeskUsersStatusColumn(pool);
    } catch (err) {
        console.error('[HELPDESK] Migration helpdesk_users status column error:', err && err.message ? err.message : err);
    }

    await safeCreateTable(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_status_history\` (
            \`id\` INT UNSIGNED NOT NULL AUTO_INCREMENT,
            \`ticket_id\` INT UNSIGNED NOT NULL,
            \`old_status\` VARCHAR(32) NULL DEFAULT NULL,
            \`new_status\` VARCHAR(32) NOT NULL,
            \`changed_by\` VARCHAR(64) NOT NULL,
            \`created_at\` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (\`id\`),
            INDEX \`idx_ticket\` (\`ticket_id\`),
            CONSTRAINT \`fk_helpdesk_status_history_ticket\`
                FOREIGN KEY (\`ticket_id\`) REFERENCES \`helpdesk_tickets\` (\`id\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `, 'helpdesk_status_history');

    await safeCreateTable(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_handler_history\` (
            \`id\` INT UNSIGNED NOT NULL AUTO_INCREMENT,
            \`ticket_id\` INT UNSIGNED NOT NULL,
            \`old_handler\` VARCHAR(64) NULL DEFAULT NULL,
            \`new_handler\` VARCHAR(64) NULL DEFAULT NULL,
            \`changed_by\` VARCHAR(64) NOT NULL,
            \`created_at\` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (\`id\`),
            INDEX \`idx_ticket\` (\`ticket_id\`),
            CONSTRAINT \`fk_helpdesk_handler_history_ticket\`
                FOREIGN KEY (\`ticket_id\`) REFERENCES \`helpdesk_tickets\` (\`id\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `, 'helpdesk_handler_history');

    await safeCreateTable(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_departments\` (
            \`id\` INT UNSIGNED NOT NULL AUTO_INCREMENT,
            \`name\` VARCHAR(64) NOT NULL,
            \`icon\` VARCHAR(64) NULL DEFAULT NULL,
            \`status\` ENUM('active','inactive') NOT NULL DEFAULT 'active',
            \`sort_order\` INT NOT NULL DEFAULT 0,
            \`ticket_form_config\` LONGTEXT NULL,
            \`created_at\` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (\`id\`),
            UNIQUE INDEX \`idx_name\` (\`name\`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `, 'helpdesk_departments');

    // Seed default departments if the table is empty
    try {
        const [countRows] = await pool.query('SELECT COUNT(*) AS cnt FROM `helpdesk_departments`');
        const cnt = countRows[0] && countRows[0].cnt ? Number(countRows[0].cnt) : 0;
        if (cnt === 0) {
            for (let i = 0; i < DEFAULT_DEPARTMENTS.length; i++) {
                const d = DEFAULT_DEPARTMENTS[i];
                await pool.execute(
                    'INSERT IGNORE INTO `helpdesk_departments` (`name`, `icon`, `sort_order`) VALUES (?, ?, ?)',
                    [d.name, d.icon, i]
                );
            }
        }
    } catch (err) {
        console.error('[HELPDESK] Seed departments error:', err && err.message ? err.message : err);
    }

    // Migration: add ticket_form_config column to existing helpdesk_departments tables
    try {
        await pool.execute(`ALTER TABLE \`helpdesk_departments\` ADD COLUMN \`ticket_form_config\` LONGTEXT NULL AFTER \`sort_order\``);
    } catch (err) {
        // ER_DUP_FIELDNAME (1060) — column already exists, safe to ignore
        if (!(err && err.errno === 1060)) {
            console.error('[HELPDESK] Migration department ticket_form_config column error:', err && err.message ? err.message : err);
        }
    }

    await safeCreateTable(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_department_permissions\` (
            \`id\` INT UNSIGNED NOT NULL AUTO_INCREMENT,
            \`department_id\` INT UNSIGNED NOT NULL,
            \`user_id\` VARCHAR(100) NOT NULL,
            \`role\` VARCHAR(50) NOT NULL DEFAULT 'Editor',
            \`created_at\` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (\`id\`),
            UNIQUE INDEX \`idx_dept_user\` (\`department_id\`, \`user_id\`),
            CONSTRAINT \`fk_hdp_department\`
                FOREIGN KEY (\`department_id\`) REFERENCES \`helpdesk_departments\` (\`id\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `, 'helpdesk_department_permissions');

    // Many-to-many: a helpdesk user can belong to multiple departments.
    await safeCreateTable(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_user_departments\` (
            \`user_id\` INT UNSIGNED NOT NULL,
            \`department\` VARCHAR(64) NOT NULL,
            PRIMARY KEY (\`user_id\`, \`department\`),
            CONSTRAINT \`fk_hud_user\`
                FOREIGN KEY (\`user_id\`) REFERENCES \`helpdesk_users\` (\`id\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `, 'helpdesk_user_departments');

    // Seed helpdesk_user_departments from the legacy single-department column so
    // existing users keep their current department after the migration.
    try {
        await pool.execute(
            'INSERT IGNORE INTO `helpdesk_user_departments` (`user_id`, `department`) SELECT `id`, `department` FROM `helpdesk_users` WHERE `department` != \'\''
        );
    } catch (err) {
        if (!(err && err.errno === 1146)) {
            console.error('[HELPDESK] Seed helpdesk_user_departments error:', err && err.message ? err.message : err);
        }
    }

    await safeCreateTable(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_tickets_statuses\` (
            \`id\` INT UNSIGNED NOT NULL AUTO_INCREMENT,
            \`department_id\` INT UNSIGNED NOT NULL,
            \`status_key\` VARCHAR(64) NOT NULL,
            \`display_label\` VARCHAR(120) NOT NULL,
            \`color_hex\` VARCHAR(7) NOT NULL DEFAULT '#757575',
            \`sort_order\` INT NOT NULL DEFAULT 0,
            \`is_terminal\` TINYINT(1) NOT NULL DEFAULT 0,
            \`is_default\` TINYINT(1) NOT NULL DEFAULT 0,
            \`created_at\` DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
            PRIMARY KEY (\`id\`),
            UNIQUE INDEX \`idx_department_status_key\` (\`department_id\`, \`status_key\`),
            INDEX \`idx_department_sort\` (\`department_id\`, \`sort_order\`, \`id\`),
            CONSTRAINT \`fk_helpdesk_ticket_status_department\`
                FOREIGN KEY (\`department_id\`) REFERENCES \`helpdesk_departments\` (\`id\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `, 'helpdesk_tickets_statuses');

    try {
        const [departmentRows] = await pool.query('SELECT `id` FROM `helpdesk_departments` ORDER BY `id`');
        for (const row of departmentRows) {
            const departmentId = toPositiveInteger(row.id, 0);
            if (!departmentId) continue;
            const [statusCountRows] = await pool.query(
                'SELECT COUNT(*) AS cnt FROM `helpdesk_tickets_statuses` WHERE `department_id` = ?',
                [departmentId]
            );
            const count = statusCountRows[0] && statusCountRows[0].cnt ? Number(statusCountRows[0].cnt) : 0;
            if (count > 0) continue;
            for (const status of DEFAULT_HELPDESK_TICKET_STATUSES) {
                await pool.execute(
                    'INSERT IGNORE INTO `helpdesk_tickets_statuses` (`department_id`, `status_key`, `display_label`, `color_hex`, `sort_order`, `is_terminal`, `is_default`) VALUES (?, ?, ?, ?, ?, ?, ?)',
                    [departmentId, status.key, status.label, status.colorHex, status.sortOrder, status.isTerminal ? 1 : 0, status.isDefault ? 1 : 0]
                );
            }
        }
    } catch (err) {
        if (!(err && err.errno === 1146)) {
            console.error('[HELPDESK] Seed helpdesk_tickets_statuses error:', err && err.message ? err.message : err);
        }
    }
}

/**
 * Return all department names assigned to a helpdesk user.
 * Falls back to the legacy `helpdesk_users.department` column if the
 * junction table is not yet populated.
 * @param {import('mysql2/promise').Pool} pool
 * @param {number} userId
 * @returns {Promise<string[]>}
 */
async function getUserDepartments(pool, userId) {
    try {
        const [rows] = await pool.query(
            'SELECT `department` FROM `helpdesk_user_departments` WHERE `user_id` = ? ORDER BY `department`',
            [userId]
        );
        return rows.map((r) => r.department);
    } catch (err) {
        if (err && err.errno === 1146) return []; // table not yet created
        throw err;
    }
}

/**
 * Replace all department rows for a user inside an existing connection
 * (so it can participate in the caller's transaction).
 * @param {import('mysql2/promise').PoolConnection} conn
 * @param {number} userId
 * @param {string[]} departments  Non-empty, validated department names.
 */
async function setUserDepartments(conn, userId, departments) {
    await conn.execute(
        'DELETE FROM `helpdesk_user_departments` WHERE `user_id` = ?',
        [userId]
    );
    if (departments.length > 0) {
        const values = departments.map((d) => [userId, d]);
        await conn.query(
            'INSERT INTO `helpdesk_user_departments` (`user_id`, `department`) VALUES ?',
            [values]
        );
    }
}

async function ensureHelpdeskUserDepartmentsTable(pool) {
    await pool.execute(`
        CREATE TABLE IF NOT EXISTS \`helpdesk_user_departments\` (
            \`user_id\` INT UNSIGNED NOT NULL,
            \`department\` VARCHAR(64) NOT NULL,
            PRIMARY KEY (\`user_id\`, \`department\`),
            CONSTRAINT \`fk_hud_user\`
                FOREIGN KEY (\`user_id\`) REFERENCES \`helpdesk_users\` (\`id\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    `);
}

async function getTicketStatusesByDepartmentIds(poolOrConn, departmentIds) {
    const uniqueDepartmentIds = [...new Set((Array.isArray(departmentIds) ? departmentIds : [])
        .map((departmentId) => toPositiveInteger(departmentId, 0))
        .filter(Boolean))];
    if (uniqueDepartmentIds.length === 0) return new Map();
    const placeholders = uniqueDepartmentIds.map(() => '?').join(', ');
    let rows;
    try {
        [rows] = await poolOrConn.query(
            `SELECT \`id\`, \`department_id\`, \`status_key\`, \`display_label\`, \`color_hex\`, \`sort_order\`, \`is_terminal\`, \`is_default\`
             FROM \`helpdesk_tickets_statuses\`
             WHERE \`department_id\` IN (${placeholders})
             ORDER BY \`department_id\`, \`sort_order\`, \`id\``,
            uniqueDepartmentIds
        );
    } catch (error) {
        if (!error || error.errno !== 1146) throw error;
        console.warn('[HELPDESK] Ticket status table unavailable; using built-in statuses');
        return new Map(uniqueDepartmentIds.map((departmentId) => [
            departmentId,
            cloneDefaultHelpdeskTicketStatuses()
        ]));
    }
    const statusesByDepartmentId = new Map();
    for (const departmentId of uniqueDepartmentIds) {
        statusesByDepartmentId.set(departmentId, []);
    }
    for (const row of rows) {
        const departmentId = toPositiveInteger(row.department_id, 0);
        if (!departmentId || !statusesByDepartmentId.has(departmentId)) continue;
        statusesByDepartmentId.get(departmentId).push(mapHelpdeskTicketStatusRow(row));
    }
    for (const departmentId of uniqueDepartmentIds) {
        const statuses = statusesByDepartmentId.get(departmentId);
        statusesByDepartmentId.set(
            departmentId,
            Array.isArray(statuses) && statuses.length ? normalizeHelpdeskTicketStatuses(statuses) : cloneDefaultHelpdeskTicketStatuses()
        );
    }
    return statusesByDepartmentId;
}

async function getDepartmentTicketStatuses(poolOrConn, departmentId) {
    const statusesByDepartmentId = await getTicketStatusesByDepartmentIds(poolOrConn, [departmentId]);
    return statusesByDepartmentId.get(toPositiveInteger(departmentId, 0)) || cloneDefaultHelpdeskTicketStatuses();
}

async function enrichDepartmentsWithTicketStatuses(poolOrConn, departments) {
    const source = Array.isArray(departments) ? departments : [];
    if (source.length === 0) return [];
    const departmentIds = source.map((department) => department.id);
    const statusesByDepartmentId = await getTicketStatusesByDepartmentIds(poolOrConn, departmentIds);
    return source.map((department) => ({
        ...department,
        ticketStatuses: statusesByDepartmentId.get(toPositiveInteger(department.id, 0)) || cloneDefaultHelpdeskTicketStatuses()
    }));
}

async function getDepartmentStatusLookupByName(poolOrConn, departmentNames) {
    const normalizedNames = [...new Set((Array.isArray(departmentNames) ? departmentNames : [])
        .map((departmentName) => toTrimmedString(departmentName))
        .filter(Boolean))];
    const lookup = new Map();
    if (normalizedNames.length === 0) return lookup;
    const placeholders = normalizedNames.map(() => '?').join(', ');
    const [departmentRows] = await poolOrConn.query(
        `SELECT \`id\`, \`name\` FROM \`helpdesk_departments\` WHERE \`name\` IN (${placeholders})`,
        normalizedNames
    );
    const statusesByDepartmentId = await getTicketStatusesByDepartmentIds(
        poolOrConn,
        departmentRows.map((row) => row.id)
    );
    for (const departmentRow of departmentRows) {
        lookup.set(
            departmentRow.name,
            statusesByDepartmentId.get(toPositiveInteger(departmentRow.id, 0)) || cloneDefaultHelpdeskTicketStatuses()
        );
    }
    for (const departmentName of normalizedNames) {
        if (!lookup.has(departmentName)) {
            lookup.set(departmentName, cloneDefaultHelpdeskTicketStatuses());
        }
    }
    return lookup;
}

function getDefaultTicketStatusKey(statuses) {
    const source = Array.isArray(statuses) && statuses.length ? statuses : cloneDefaultHelpdeskTicketStatuses();
    const defaultStatus = source.find((status) => status.isDefault) || source.find((status) => !status.isTerminal) || source[0];
    return defaultStatus ? defaultStatus.key : 'open';
}

function isTerminalTicketStatus(statuses, statusKey) {
    const normalizedStatusKey = toTrimmedString(statusKey);
    const match = (Array.isArray(statuses) ? statuses : []).find((status) => status.key === normalizedStatusKey);
    if (match) return Boolean(match.isTerminal);
    return normalizedStatusKey === 'closed' || normalizedStatusKey === 'resolved';
}

function getTicketStatusLabel(statuses, statusKey) {
    const normalizedStatusKey = toTrimmedString(statusKey);
    const match = (Array.isArray(statuses) ? statuses : []).find((status) => status.key === normalizedStatusKey);
    return match ? match.label : normalizedStatusKey;
}

async function replaceDepartmentTicketStatuses(conn, departmentId, departmentName, rawStatuses) {
    const nextStatuses = normalizeHelpdeskTicketStatuses(rawStatuses);
    const [existingRows] = await conn.query(
        'SELECT `id`, `status_key` FROM `helpdesk_tickets_statuses` WHERE `department_id` = ? ORDER BY `sort_order`, `id`',
        [departmentId]
    );
    const existingById = new Map();
    for (const row of existingRows) {
        existingById.set(toPositiveInteger(row.id, 0), toTrimmedString(row.status_key));
    }
    const nextIds = new Set(nextStatuses.map((status) => toPositiveInteger(status.id, 0)).filter(Boolean));
    const nextDefaultStatusKey = getDefaultTicketStatusKey(nextStatuses);
    for (const status of nextStatuses) {
        const existingKey = existingById.get(toPositiveInteger(status.id, 0));
        if (existingKey && existingKey !== status.key) {
            await conn.execute(
                'UPDATE `helpdesk_tickets` SET `status` = ? WHERE `department` = ? AND `status` = ?',
                [status.key, departmentName, existingKey]
            );
        }
    }
    for (const row of existingRows) {
        const existingId = toPositiveInteger(row.id, 0);
        const existingKey = toTrimmedString(row.status_key);
        if (existingId && nextIds.has(existingId)) continue;
        await conn.execute(
            'UPDATE `helpdesk_tickets` SET `status` = ? WHERE `department` = ? AND `status` = ?',
            [nextDefaultStatusKey, departmentName, existingKey]
        );
    }
    for (const status of nextStatuses) {
        if (toPositiveInteger(status.id, 0)) {
            await conn.execute(
                'UPDATE `helpdesk_tickets_statuses` SET `status_key` = ?, `display_label` = ?, `color_hex` = ?, `sort_order` = ?, `is_terminal` = ?, `is_default` = ? WHERE `id` = ? AND `department_id` = ?',
                [status.key, status.label, status.colorHex, status.sortOrder, status.isTerminal ? 1 : 0, status.isDefault ? 1 : 0, status.id, departmentId]
            );
        } else {
            await conn.execute(
                'INSERT INTO `helpdesk_tickets_statuses` (`department_id`, `status_key`, `display_label`, `color_hex`, `sort_order`, `is_terminal`, `is_default`) VALUES (?, ?, ?, ?, ?, ?, ?)',
                [departmentId, status.key, status.label, status.colorHex, status.sortOrder, status.isTerminal ? 1 : 0, status.isDefault ? 1 : 0]
            );
        }
    }
    const removableIds = existingRows
        .map((row) => toPositiveInteger(row.id, 0))
        .filter((existingId) => existingId && !nextIds.has(existingId));
    if (removableIds.length > 0) {
        const deletePlaceholders = removableIds.map(() => '?').join(', ');
        await conn.query(
            `DELETE FROM \`helpdesk_tickets_statuses\` WHERE \`department_id\` = ? AND \`id\` IN (${deletePlaceholders})`,
            [departmentId, ...removableIds]
        );
    }
}

function getHelpdeskRoleDepartments(roleInfo) {
    if (!roleInfo) return [];
    if (Array.isArray(roleInfo.departments) && roleInfo.departments.length) {
        return roleInfo.departments.map((department) => toTrimmedString(department)).filter(Boolean);
    }
    const primaryDepartment = toTrimmedString(roleInfo.department || '');
    return primaryDepartment ? [primaryDepartment] : [];
}

function canViewDepartmentTickets(roleInfo, departmentName) {
    if (!roleInfo) return false;
    if (roleInfo.role === 'Admin') return true;
    const ticketDepartment = toTrimmedString(departmentName);
    return getHelpdeskRoleDepartments(roleInfo).includes(ticketDepartment);
}

function canManageDepartmentTickets(roleInfo, departmentName) {
    if (!roleInfo) return false;
    if (roleInfo.role !== 'Admin' && roleInfo.role !== 'Editor') return false;
    return canViewDepartmentTickets(roleInfo, departmentName);
}

function mapTicketRow(row) {
    return {
        id: row.id,
        creatorUsername: row.creator_username,
        department: row.department,
        title: row.title,
        description: row.description,
        location: row.location || null,
        phone: row.phone || null,
        attachmentUrl: row.attachment_url || null,
        customFields: parseTicketCustomFields(row.custom_fields_json),
        status: row.status,
        handlerUsername: row.handler_username || null,
        createdAt: row.created_at instanceof Date ? row.created_at.toISOString() : String(row.created_at || ''),
        updatedAt: row.updated_at instanceof Date ? row.updated_at.toISOString() : String(row.updated_at || '')
    };
}

const IT_HELPDESK_DEPARTMENT = 'מערכות מידע';

function normalizeItDepartmentText(value) {
    return String(value || '')
        .normalize('NFKC')
        .replace(/[\u200B-\u200D\uFEFF\u00A0]/g, ' ')
        .replace(/\s+/g, ' ')
        .trim();
}

function fullNameHasItDepartment(fullName) {
    return normalizeItDepartmentText(fullName).includes(IT_HELPDESK_DEPARTMENT);
}

async function getHelpdeskUserRole(pool, username) {
    if (!username) return null;
    try {
        const [rows] = await pool.query(
            'SELECT `id`, `username`, `role`, `department` FROM `helpdesk_users` WHERE `username` = ? LIMIT 1',
            [username]
        );
        let row = rows.length ? rows[0] : null;
        let departments = [];
        if (row) {
            // Load multi-department list; fall back to the legacy single-dept column.
            departments = await getUserDepartments(pool, row.id);
            if (departments.length === 0 && row.department) {
                departments = [row.department];
            }
        }

        const [subscribeRows] = await pool.query(
            'SELECT `FullName` FROM `Subscribe` WHERE `User` = ? LIMIT 1',
            [username]
        );
        const fullName = subscribeRows.length ? subscribeRows[0].FullName : '';
        if (fullNameHasItDepartment(fullName) && !departments.includes(IT_HELPDESK_DEPARTMENT)) {
            departments = [...departments, IT_HELPDESK_DEPARTMENT];
        }

        if (!row) {
            if (!fullNameHasItDepartment(fullName)) return null;
            return {
                username,
                role: 'Editor',
                department: IT_HELPDESK_DEPARTMENT,
                departments,
                fullName
            };
        }

        return {
            username: row.username,
            role: row.role,
            department: row.department,
            departments,
            fullName
        };
    } catch (err) {
        // ER_NO_SUCH_TABLE (1146) — table doesn't exist yet, treat as no role.
        if (err && err.errno === 1146) return null;
        throw err;
    }
}

async function getActiveDepartments(pool) {
    try {
        const [rows] = await pool.query(
            'SELECT `id`, `name`, `icon`, `status`, `sort_order` FROM `helpdesk_departments` WHERE `status` = ? ORDER BY `sort_order`, `id`',
            ['active']
        );
        if (!Array.isArray(rows) || rows.length === 0) return [];
        return rows.map((r) => ({
            id: r.id,
            name: r.name,
            icon: r.icon || null,
            status: r.status || 'active',
            sortOrder: Number.isFinite(r.sort_order) ? r.sort_order : Number(r.sort_order || 0)
        }));
    } catch (err) {
        // If the departments table is missing (first-run race / not created yet),
        // treat as no active records so callers can continue gracefully.
        if (err && err.errno === 1146) return [];
        throw err;
    }
}

function registerHelpdeskController(app, deps = {}) {
    const { requireAuthorizedUser, env = {}, buildGoogleSheetGetUrl, fetchWithRetry, sendPushNotificationToUser, notifyRealtimeClients } = deps;

    const pool = createHelpdeskPool(env);

    // Store the table-initialization promise so every endpoint handler can await
    // it before running queries.  This eliminates the startup race (request
    // arriving before tables exist) and enables automatic retry when the first
    // attempt failed (e.g. DB temporarily unreachable at process start).
    let _tablesReady = ensureHelpdeskTables(pool);
    _tablesReady.catch((error) => {
        console.error('[HELPDESK] Failed to ensure tables:', error && error.message ? error.message : error);
        // Reset so the next endpoint call triggers a fresh attempt.
        _tablesReady = null;
    });

    // Returns a promise that resolves once all helpdesk tables exist.
    // If the previous attempt failed, a new attempt is started automatically.
    function getTablesReady() {
        if (!_tablesReady) {
            _tablesReady = ensureHelpdeskTables(pool);
            _tablesReady.catch((err) => {
                console.error('[HELPDESK] Retry to ensure tables failed:', err && err.message ? err.message : err);
                _tablesReady = null;
            });
        }
        return _tablesReady;
    }

    const requireUser = typeof requireAuthorizedUser === 'function'
        ? requireAuthorizedUser({
            required: true,
            candidateKeys: ['user'],
            onError: (_req, res, resolution) =>
                res.status(resolution.status || 401).json({
                    result: 'error',
                    message: resolution.error || 'Authentication required'
                })
        })
        : (_req, _res, next) => next();

    const helpdeskAdminMutationIpRateLimit = rateLimit({
        windowMs: 60 * 1000,
        limit: 10,
        standardHeaders: true,
        legacyHeaders: false,
        keyGenerator: getRateLimitIpKey,
        handler: (_req, res, _next, options) => {
            const retryAfterSeconds = Math.ceil(options.windowMs / 1000);
            res.setHeader('Retry-After', String(retryAfterSeconds));
            return res.status(429).json({
                result: 'error',
                message: 'יותר מדי בקשות. נסה שוב בעוד דקה.',
                retryAfterSeconds
            });
        }
    });

    const helpdeskReadIpRateLimit = rateLimit({
        windowMs: 60 * 1000,
        limit: 60,
        standardHeaders: true,
        legacyHeaders: false,
        keyGenerator: getRateLimitIpKey,
        handler: (_req, res, _next, options) => {
            const retryAfterSeconds = Math.ceil(options.windowMs / 1000);
            res.setHeader('Retry-After', String(retryAfterSeconds));
            return res.status(429).json({
                result: 'error',
                message: 'יותר מדי בקשות. נסה שוב בעוד דקה.',
                retryAfterSeconds
            });
        }
    });

    // Per-user-per-endpoint rate limiting middleware factory.
    // The key combines the user identity with the normalised route path so that
    // each endpoint maintains its own independent quota.  Previously the key was
    // user-only, which meant that GET poll-timer requests (30 req/min limit)
    // accumulated timestamps that were then counted against the stricter PUT
    // status-update endpoint (10 req/min limit), causing spurious 429 errors.
    function helpdeskRateLimit(maxAttempts, windowMs) {
        return function (req, res, next) {
            const user = toTrimmedString(req.resolvedUser || req.body && req.body.user || '');
            const routeKey = toTrimmedString(req.route && req.route.path || req.path || '');
            const limitKey = user ? `${user}:${routeKey}` : '';
            if (!consumeHelpdeskRateLimit(limitKey, maxAttempts, windowMs).allowed) {
                return res.status(429).json({ result: 'error', message: 'יותר מדי בקשות. נסה שוב בעוד דקה.' });
            }
            return next();
        };
    }

    createItHelpdeskAgentController({
        pool,
        getTablesReady,
        getHelpdeskUserRole,
        uploadDir: deps.uploadDir,
        env,
    }).registerRoutes(app, requireUser, helpdeskRateLimit(5, 60 * 1000));

    // GET /helpdesk/locations - Fetch locations from Google Sheet (HelpDeskLocation sheet, column A)
    registerReadRoute(app, ['/helpdesk/locations', '/notify/helpdesk/locations'], requireUser, helpdeskRateLimit(30, 60 * 1000), async (req, res) => {
        if (typeof buildGoogleSheetGetUrl !== 'function' || typeof fetchWithRetry !== 'function') {
            console.error('[HELPDESK] Missing buildGoogleSheetGetUrl or fetchWithRetry dependency');
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת המיקומים' });
        }
        try {
            const url = buildGoogleSheetGetUrl({ action: 'get_helpdesk_locations' });
            const response = await fetchWithRetry(url, {}, { timeoutMs: 10000, retries: 1, backoffMs: 500 });
            if (!response.ok) {
                console.error('[HELPDESK] Failed to fetch locations from sheet, status:', response.status);
                return res.status(502).json({ result: 'error', message: 'שגיאה בטעינת המיקומים מהגיליון' });
            }
            const payload = await response.json();
            // Expect { result: 'success', locations: string[] }
            const locations = Array.isArray(payload && payload.locations)
                ? payload.locations.map(loc => toTrimmedString(loc)).filter(Boolean)
                : [];
            return res.json({ result: 'success', locations });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to fetch locations';
            console.error('[HELPDESK] Fetch locations error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת המיקומים' });
        }
    });

    // POST /helpdesk/tickets - Create a new ticket
    app.post(['/helpdesk/tickets', '/notify/helpdesk/tickets'], requireUser, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const department = toTrimmedString(body.department || '');
        const title = toTrimmedString(body.title || '');
        const description = toTrimmedString(body.description || '');
        const location = toTrimmedString(body.location || '') || null;
        const phone = toTrimmedString(body.phone || '') || null;
        const attachmentUrl = toTrimmedString(body.attachmentUrl || '') || null;
        const customFieldsInput = body.customFields;

        if (!department) {
            return res.status(400).json({ result: 'error', message: 'יש לבחור מחלקה' });
        }
        try {
            await getTablesReady();
            const activeDepts = await getActiveDepartments(pool);
            if (!activeDepts.some((d) => d.name === department)) {
                return res.status(400).json({ result: 'error', message: 'מחלקה לא תקינה' });
            }
            let departmentId = 0;
            let departmentStatuses = cloneDefaultHelpdeskTicketStatuses();
            let departmentFormFields = [];
            let initialFormVisibility = { ...DEFAULT_INITIAL_FORM_VISIBILITY };
            try {
                const [departmentRows] = await pool.query(
                    'SELECT `id`, `ticket_form_config` FROM `helpdesk_departments` WHERE `name` = ? LIMIT 1',
                    [department]
                );
                if (departmentRows.length) {
                    departmentId = toPositiveInteger(departmentRows[0].id, 0);
                    const parsedConfig = parseDepartmentTicketFormConfigDetails(departmentRows[0].ticket_form_config);
                    departmentFormFields = parsedConfig.fields;
                    initialFormVisibility = parsedConfig.initialForm;
                    if (departmentId) {
                        departmentStatuses = await getDepartmentTicketStatuses(pool, departmentId);
                    }
                }
            } catch (deptConfigErr) {
                if (!(deptConfigErr && deptConfigErr.errno === 1146)) {
                    throw deptConfigErr;
                }
            }
            if (initialFormVisibility.title && !title) {
                return res.status(400).json({ result: 'error', message: 'יש להזין כותרת לקריאה' });
            }
            if (initialFormVisibility.description && !description) {
                return res.status(400).json({ result: 'error', message: 'יש להזין תיאור לקריאה' });
            }
            if (initialFormVisibility.location && !location) {
                return res.status(400).json({ result: 'error', message: 'יש לבחור מיקום' });
            }
            const customFieldsValidation = validateAndNormalizeTicketCustomFields(departmentFormFields, customFieldsInput);
            if (!customFieldsValidation.ok) {
                return res.status(400).json({ result: 'error', message: customFieldsValidation.message || 'שדות מותאמים אינם תקינים' });
            }
            const customFieldsJson = Object.keys(customFieldsValidation.data || {}).length
                ? JSON.stringify(customFieldsValidation.data)
                : null;
            const normalizedTitle = title || `פנייה למחלקה ${department}`;
            const normalizedDescription = description || 'ללא תיאור';
            const initialStatusKey = getDefaultTicketStatusKey(departmentStatuses);
            const [result] = await pool.execute(
                'INSERT INTO `helpdesk_tickets` (`creator_username`, `department`, `title`, `description`, `location`, `phone`, `attachment_url`, `custom_fields_json`, `status`) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
                [user, department, normalizedTitle, normalizedDescription, location, phone, attachmentUrl, customFieldsJson, initialStatusKey]
            );
            const insertId = result.insertId;
            // Record initial status in history. Awaited so the entry is
            // guaranteed to exist before the response is sent, even if this is the
            // only way the ticket gets a history entry (e.g. status is never changed).
            try {
                await pool.execute(
                    'INSERT INTO `helpdesk_status_history` (`ticket_id`, `old_status`, `new_status`, `changed_by`) VALUES (?, NULL, ?, ?)',
                    [insertId, initialStatusKey, user]
                );
            } catch (histErr) {
                console.error('[HELPDESK] Insert status history error:', histErr && histErr.message ? histErr.message : histErr);
            }
            const [rows] = await pool.query(
                'SELECT * FROM `helpdesk_tickets` WHERE `id` = ?',
                [insertId]
            );
            const ticket = rows[0] ? mapTicketRow(rows[0]) : null;

            // Send confirmation message to creator under 'מוקד איחוד' chat
            if (typeof sendPushNotificationToUser === 'function') {
                const ticketMsgText = `Ticket #${insertId} - ${normalizedTitle}`;
                void sendPushNotificationToUser(user, {
                    title: 'מוקד איחוד',
                    body: { shortText: ticketMsgText, longText: ticketMsgText },
                    data: { type: 'helpdesk_ticket', ticketId: String(insertId), messageText: ticketMsgText }
                }, 'מוקד איחוד', {
                    messageId: `helpdesk-ticket-${insertId}`,
                    skipBadge: false,
                    singlePerUser: true,
                    allowSecondAttempt: false
                }).catch((err) => {
                    console.warn('[HELPDESK] Ticket creation push failed:', err && err.message ? err.message : err);
                });
            }

            return res.status(201).json({ result: 'success', ticket });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to create ticket';
            console.error('[HELPDESK] Create ticket error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה ביצירת הקריאה' });
        }
    });

    // GET /helpdesk/tickets/user - Get current user's tickets + role context
    registerReadRoute(app, ['/helpdesk/tickets/user', '/notify/helpdesk/tickets/user'], requireUser, helpdeskRateLimit(30, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        try {
            await getTablesReady();
            const [roleInfo, ticketRows, assignedRows] = await Promise.all([
                getHelpdeskUserRole(pool, user),
                pool.query(
                    'SELECT * FROM `helpdesk_tickets` WHERE `creator_username` = ? ORDER BY `created_at` DESC LIMIT 100',
                    [user]
                ),
                pool.query(
                    'SELECT * FROM `helpdesk_tickets` WHERE `handler_username` = ? ORDER BY `created_at` DESC LIMIT 100',
                    [user]
                )
            ]);

            const myTickets = ticketRows[0].map(mapTicketRow);
            const assignedTickets = assignedRows[0].map(mapTicketRow);
            const statusLookupByDepartment = await getDepartmentStatusLookupByName(
                pool,
                [...new Set([...myTickets, ...assignedTickets].map((ticket) => ticket.department))]
            );
            const ongoing = myTickets.filter((ticket) => !isTerminalTicketStatus(statusLookupByDepartment.get(ticket.department), ticket.status));
            const past = myTickets.filter((ticket) => isTerminalTicketStatus(statusLookupByDepartment.get(ticket.department), ticket.status));
            const assigned = assignedTickets.filter((ticket) => !isTerminalTicketStatus(statusLookupByDepartment.get(ticket.department), ticket.status));

            const myRole = roleInfo ? { role: roleInfo.role, department: roleInfo.department, departments: roleInfo.departments || [roleInfo.department] } : null;

            async function mapHandlersWithDepartments(rows) {
                const handlers = (Array.isArray(rows) ? rows : []).map((r) => ({
                    id: r.id,
                    username: r.username,
                    role: r.role,
                    department: r.department,
                    departments: []
                }));
                if (handlers.length === 0) {
                    return [];
                }

                try {
                    const userIds = handlers.map((handler) => handler.id);
                    const placeholders = userIds.map(() => '?').join(', ');
                    const [deptRows] = await pool.query(
                        `SELECT \`user_id\`, \`department\` FROM \`helpdesk_user_departments\` WHERE \`user_id\` IN (${placeholders}) ORDER BY \`department\``,
                        userIds
                    );
                    const deptsByUserId = {};
                    for (const row of deptRows) {
                        if (!deptsByUserId[row.user_id]) deptsByUserId[row.user_id] = [];
                        deptsByUserId[row.user_id].push(row.department);
                    }
                    return handlers.map((handler) => ({
                        username: handler.username,
                        role: handler.role,
                        department: handler.department,
                        departments: deptsByUserId[handler.id] && deptsByUserId[handler.id].length
                            ? deptsByUserId[handler.id]
                            : (handler.department ? [handler.department] : [])
                    }));
                } catch (_error) {
                    return handlers.map((handler) => ({
                        username: handler.username,
                        role: handler.role,
                        department: handler.department,
                        departments: handler.department ? [handler.department] : []
                    }));
                }
            }

            // If user is an Editor or Admin, fetch tickets from ALL of their departments.
            let editorTickets = null;
            let handlers = null;
            if (roleInfo) {
                const userDepts = roleInfo.departments && roleInfo.departments.length
                    ? roleInfo.departments
                    : [roleInfo.department];

                if (userDepts.length === 1) {
                    const [editorTicketRows, handlerRows] = await Promise.all([
                        pool.query(
                            'SELECT * FROM `helpdesk_tickets` WHERE `department` = ? ORDER BY `created_at` DESC LIMIT 200',
                            [userDepts[0]]
                        ),
                        pool.query(
                            'SELECT hu.`id`, hu.`username`, hu.`role`, hu.`department` FROM `helpdesk_users` hu INNER JOIN `helpdesk_user_departments` hud ON hud.`user_id` = hu.`id` WHERE hud.`department` = ? ORDER BY hu.`username` ASC',
                            [userDepts[0]]
                        )
                    ]);
                    editorTickets = editorTicketRows[0].map(mapTicketRow);
                    handlers = await mapHandlersWithDepartments(handlerRows[0]);
                } else {
                    const deptsPlaceholders = userDepts.map(() => '?').join(', ');
                    const [editorTicketRows, handlerRows] = await Promise.all([
                        pool.query(
                            `SELECT * FROM \`helpdesk_tickets\` WHERE \`department\` IN (${deptsPlaceholders}) ORDER BY \`created_at\` DESC LIMIT 200`,
                            userDepts
                        ),
                        pool.query(
                            `SELECT DISTINCT hu.\`id\`, hu.\`username\`, hu.\`role\`, hu.\`department\` FROM \`helpdesk_users\` hu INNER JOIN \`helpdesk_user_departments\` hud ON hud.\`user_id\` = hu.\`id\` WHERE hud.\`department\` IN (${deptsPlaceholders}) ORDER BY hu.\`username\` ASC`,
                            userDepts
                        )
                    ]);
                    editorTickets = editorTicketRows[0].map(mapTicketRow);
                    handlers = await mapHandlersWithDepartments(handlerRows[0]);
                }
            }

            return res.json({ result: 'success', ongoing, past, assigned, myRole, editorTickets, handlers });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to load tickets';
            console.error('[HELPDESK] Load user tickets error:', {
                code: error && error.code,
                errno: error && error.errno,
                sqlState: error && error.sqlState,
                message
            });
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת הקריאות' });
        }
    });

    // PUT/POST /helpdesk/tickets/:id/handler - Editor/Admin assigns a handler to a ticket
    // POST is accepted alongside PUT so that browser clients behind reverse proxies that
    // strip PUT from CORS preflight Allow-Methods responses can still reach this endpoint.
    async function assignHandlerHandler(req, res) {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const ticketId = toPositiveInteger(req.params && req.params.id, 0);
        if (!ticketId) {
            return res.status(400).json({ result: 'error', message: 'מזהה קריאה לא תקין' });
        }
        const body = req.body && typeof req.body === 'object' ? req.body : {};
        // handler_username may be null to unassign
        const handlerUsername = body.handler_username === null ? null : toTrimmedString(body.handler_username || '');

        try {
            await getTablesReady();
            // Verify editor role for this user
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || (editorRole.role !== 'Admin' && editorRole.role !== 'Editor')) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאת עורך' });
            }

            // Verify ticket exists and that the editor can access its department
            const [ticketRows] = await pool.query(
                'SELECT `id`, `title`, `department`, `handler_username` FROM `helpdesk_tickets` WHERE `id` = ?',
                [ticketId]
            );
            if (!ticketRows.length) {
                return res.status(404).json({ result: 'error', message: 'קריאה לא נמצאה' });
            }
            const ticketDept = ticketRows[0].department;
            if (!canManageDepartmentTickets(editorRole, ticketDept)) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה לקריאה ממחלקה אחרת' });
            }

            // If assigning a handler, verify handler has access to the ticket's department
            if (handlerUsername) {
                const handlerRole = await getHelpdeskUserRole(pool, handlerUsername);
                if (!handlerRole || !canManageDepartmentTickets(handlerRole, ticketDept)) {
                    return res.status(400).json({ result: 'error', message: 'המטפל חייב להיות עורך באותה מחלקה' });
                }
            }

            const oldHandler = ticketRows[0].handler_username || null;

            await pool.execute(
                'UPDATE `helpdesk_tickets` SET `handler_username` = ? WHERE `id` = ?',
                [handlerUsername || null, ticketId]
            );

            // Record handler change in history (fire-and-forget so it never blocks the response).
            pool.execute(
                'INSERT INTO `helpdesk_handler_history` (`ticket_id`, `old_handler`, `new_handler`, `changed_by`) VALUES (?, ?, ?, ?)',
                [ticketId, oldHandler, handlerUsername || null, user]
            ).catch((histErr) => {
                console.error('[HELPDESK] Insert handler history error:', histErr && histErr.message ? histErr.message : histErr);
            });

            // Fire-and-forget push notification to the newly assigned handler.
            // Only sent when a handler is being assigned (not unassigned) and only
            // when the handler is a different user from the assigning editor.
            if (handlerUsername && handlerUsername !== user && typeof sendPushNotificationToUser === 'function') {
                const ticketTitle = toTrimmedString(ticketRows[0].title || '');
                const assignMsgText = `שויכת לקריאה מספר #${ticketId} ${ticketTitle}`.trim();
                const notificationData = {
                    title: 'מוקד איחוד',
                    body: {
                        shortText: assignMsgText,
                        longText: assignMsgText
                    },
                    data: {
                        type: 'helpdesk_ticket',
                        ticketId: String(ticketId),
                        ticketTitle: ticketTitle,
                        messageText: assignMsgText
                    }
                };
                void sendPushNotificationToUser(handlerUsername, notificationData, 'מוקד איחוד', {
                    messageId: `helpdesk-handler-${ticketId}-${Date.now()}`,
                    skipBadge: false,
                    singlePerUser: true,
                    allowSecondAttempt: false
                }).catch((err) => {
                    console.warn('[HELPDESK] Push notification to handler failed:', err && err.message ? err.message : err);
                });
            }

            return res.json({ result: 'success' });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to assign handler';
            console.error('[HELPDESK] Assign handler error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בשיוך מטפל' });
        }
    }
    app.put(['/helpdesk/tickets/:id/handler', '/notify/helpdesk/tickets/:id/handler'], requireUser, helpdeskRateLimit(20, 60 * 1000), assignHandlerHandler);
    app.post(['/helpdesk/tickets/:id/handler', '/notify/helpdesk/tickets/:id/handler'], requireUser, helpdeskRateLimit(20, 60 * 1000), assignHandlerHandler);

    // PATCH /helpdesk/tickets/:id/department - Editor/Admin transfers a ticket to another department
    async function transferTicketDepartmentHandler(req, res) {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const ticketId = toPositiveInteger(req.params && req.params.id, 0);
        if (!ticketId) {
            return res.status(400).json({ result: 'error', message: 'מזהה קריאה לא תקין' });
        }
        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const departmentId = toPositiveInteger(body.department_id, 0);
        if (!departmentId) {
            return res.status(400).json({ result: 'error', message: 'מחלקה חדשה לא תקינה' });
        }

        try {
            await getTablesReady();
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || (editorRole.role !== 'Admin' && editorRole.role !== 'Editor')) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאת עורך' });
            }

            const [ticketRows] = await pool.query(
                'SELECT `id`, `title`, `creator_username`, `handler_username`, `department`, `status` FROM `helpdesk_tickets` WHERE `id` = ?',
                [ticketId]
            );
            if (!ticketRows.length) {
                return res.status(404).json({ result: 'error', message: 'קריאה לא נמצאה' });
            }
            const ticket = ticketRows[0];
            if (!canManageDepartmentTickets(editorRole, ticket.department)) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה להעביר קריאה ממחלקה אחרת' });
            }

            const [departmentRows] = await pool.query(
                'SELECT `id`, `name`, `status` FROM `helpdesk_departments` WHERE `id` = ? LIMIT 1',
                [departmentId]
            );
            if (!departmentRows.length || departmentRows[0].status !== 'active') {
                return res.status(400).json({ result: 'error', message: 'מחלקת היעד אינה פעילה או לא קיימת' });
            }

            const targetDepartment = toTrimmedString(departmentRows[0].name || '');
            if (!targetDepartment) {
                return res.status(400).json({ result: 'error', message: 'מחלקת היעד אינה תקינה' });
            }
            if (ticket.department === targetDepartment) {
                return res.status(400).json({ result: 'error', message: 'הקריאה כבר משויכת למחלקה זו' });
            }

            const previousHandler = ticket.handler_username || null;
            await pool.execute(
                'UPDATE `helpdesk_tickets` SET `department` = ?, `handler_username` = NULL WHERE `id` = ?',
                [targetDepartment, ticketId]
            );

            if (previousHandler) {
                pool.execute(
                    'INSERT INTO `helpdesk_handler_history` (`ticket_id`, `old_handler`, `new_handler`, `changed_by`) VALUES (?, ?, ?, ?)',
                    [ticketId, previousHandler, null, user]
                ).catch((histErr) => {
                    console.error('[HELPDESK] Insert handler reset history error:', histErr && histErr.message ? histErr.message : histErr);
                });
            }

            const [[updatedTicketRow]] = await pool.query(
                'SELECT * FROM `helpdesk_tickets` WHERE `id` = ? LIMIT 1',
                [ticketId]
            );

            return res.json({
                result: 'success',
                ticket: updatedTicketRow ? mapTicketRow(updatedTicketRow) : {
                    id: ticketId,
                    creatorUsername: ticket.creator_username,
                    department: targetDepartment,
                    title: ticket.title,
                    description: '',
                    status: ticket.status,
                    handlerUsername: null
                }
            });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to transfer ticket department';
            console.error('[HELPDESK] Transfer ticket department error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בהעברת הקריאה למחלקה אחרת' });
        }
    }
    app.patch(['/helpdesk/tickets/:id/department', '/notify/helpdesk/tickets/:id/department'], requireUser, helpdeskAdminMutationIpRateLimit, helpdeskRateLimit(10, 60 * 1000), transferTicketDepartmentHandler);
    app.put(['/helpdesk/tickets/:id/department', '/notify/helpdesk/tickets/:id/department'], requireUser, helpdeskAdminMutationIpRateLimit, helpdeskRateLimit(10, 60 * 1000), transferTicketDepartmentHandler);

    // POST /helpdesk/tickets/:id/notes - Add a note to a ticket
    app.post(['/helpdesk/tickets/:id/notes', '/notify/helpdesk/tickets/:id/notes'], requireUser, helpdeskRateLimit(20, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const ticketId = toPositiveInteger(req.params && req.params.id, 0);
        if (!ticketId) {
            return res.status(400).json({ result: 'error', message: 'מזהה קריאה לא תקין' });
        }
        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const noteText = toTrimmedString(body.note_text || '');
        const attachmentUrl = toTrimmedString(body.attachment_url || '');
        if (!noteText && !attachmentUrl) {
            return res.status(400).json({ result: 'error', message: 'יש להזין טקסט הערה או לצרף קובץ' });
        }

        // Validate attachment_url if provided: must be a relative /notify/uploads/ path with safe characters
        if (attachmentUrl && !/^\/notify\/uploads\/[\w\-\.]+$/.test(attachmentUrl)) {
            return res.status(400).json({ result: 'error', message: 'כתובת קובץ לא תקינה' });
        }

        try {
            await getTablesReady();
            // Verify the ticket exists and the user is authorized (creator, handler, or Editor/Admin of same dept)
            const [ticketRows] = await pool.query(
                'SELECT `id`, `title`, `creator_username`, `handler_username`, `department` FROM `helpdesk_tickets` WHERE `id` = ?',
                [ticketId]
            );
            if (!ticketRows.length) {
                return res.status(404).json({ result: 'error', message: 'קריאה לא נמצאה' });
            }
            const ticket = ticketRows[0];
            const isDirectUser = ticket.creator_username === user || ticket.handler_username === user;
            let isAuthorized = isDirectUser;
            if (!isAuthorized) {
                const editorRole = await getHelpdeskUserRole(pool, user);
                isAuthorized = canManageDepartmentTickets(editorRole, ticket.department);
            }
            if (!isAuthorized) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה להוסיף הערה לקריאה זו' });
            }

            const [result] = await pool.execute(
                'INSERT INTO `helpdesk_notes` (`ticket_id`, `author_username`, `note_text`, `attachment_url`) VALUES (?, ?, ?, ?)',
                [ticketId, user, noteText, attachmentUrl || null]
            );
            const noteId = result.insertId;
            const [[noteRow]] = await pool.query(
                'SELECT `id`, `ticket_id`, `author_username`, `note_text`, `attachment_url`, `created_at` FROM `helpdesk_notes` WHERE `id` = ?',
                [noteId]
            );
            const note = noteRow ? {
                id: noteRow.id,
                ticketId: noteRow.ticket_id,
                authorUsername: noteRow.author_username,
                noteText: noteRow.note_text,
                attachmentUrl: noteRow.attachment_url || null,
                createdAt: noteRow.created_at instanceof Date ? noteRow.created_at.toISOString() : String(noteRow.created_at || '')
            } : { id: noteId, ticketId, authorUsername: user, noteText, attachmentUrl: attachmentUrl || null, createdAt: new Date().toISOString() };

            // ── Notify ticket participants ──────────────────────────────────────
            // Deliver note updates to both the creator and assigned handler
            // (excluding the author) so all directly-related users are alerted.
            const recipients = [...new Set([ticket.creator_username, ticket.handler_username].filter(Boolean))]
                .filter((recipient) => recipient !== user);
            if (recipients.length) {
                const ticketTitle = String(ticket.title || ticket.description || '').trim().substring(0, 80);
                const shortNote = noteText
                    ? noteText.substring(0, 200)
                    : (attachmentUrl ? 'צורף קובץ לעדכון הקריאה' : '');
                const ticketLabel = ticketTitle
                    ? `Ticket #${ticketId} - ${ticketTitle}`
                    : `Ticket #${ticketId}`;
                const noteMsgText = shortNote ? `${ticketLabel}: ${shortNote}` : ticketLabel;
                const notificationData = {
                    messageId: `helpdesk-note-${noteId}`,
                    title: 'מוקד איחוד',
                    body: {
                        shortText: noteMsgText,
                        longText: noteMsgText
                    },
                    data: {
                        type: 'helpdesk_ticket',
                        ticketId: String(ticketId),
                        noteId: String(noteId),
                        noteText: shortNote,
                        messageText: noteMsgText
                    }
                };

                if (typeof sendPushNotificationToUser === 'function') {
                    for (const recipient of recipients) {
                        void sendPushNotificationToUser(recipient, notificationData, 'מוקד איחוד', {
                            messageId: `helpdesk-note-${noteId}`,
                            skipBadge: false,
                            singlePerUser: true,
                            allowSecondAttempt: false
                        }).catch((err) => {
                            console.warn('[HELPDESK] Note push failed:', err && err.message ? err.message : err);
                        });
                    }
                }

                if (typeof notifyRealtimeClients === 'function') {
                    for (const recipient of recipients) {
                        try {
                            notifyRealtimeClients(recipient, {
                                type: 'helpdesk',
                                ticketId: String(ticketId),
                                noteId: String(noteId),
                                noteText: shortNote,
                                title: notificationData.title,
                                timestamp: Date.now()
                            });
                        } catch (notifyErr) {
                            console.warn('[HELPDESK] notifyRealtimeClients error:', notifyErr && notifyErr.message ? notifyErr.message : notifyErr);
                        }
                    }
                }
            }

            return res.status(201).json({ result: 'success', noteId, note });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to add note';
            console.error('[HELPDESK] Add note error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בהוספת ההערה' });
        }
    });

    // GET /helpdesk/tickets/:id/notes - Get notes for a ticket
    registerReadRouteWithPostAlias(app, ['/helpdesk/tickets/:id/notes', '/notify/helpdesk/tickets/:id/notes'], ['/helpdesk/tickets/:id/notes/list', '/notify/helpdesk/tickets/:id/notes/list'], requireUser, helpdeskRateLimit(30, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const ticketId = toPositiveInteger(req.params && req.params.id, 0);
        if (!ticketId) {
            return res.status(400).json({ result: 'error', message: 'מזהה קריאה לא תקין' });
        }

        try {
            await getTablesReady();
            // Verify the ticket exists and the user is authorized
            const [ticketRows] = await pool.query(
                'SELECT `id`, `creator_username`, `handler_username`, `department` FROM `helpdesk_tickets` WHERE `id` = ?',
                [ticketId]
            );
            if (!ticketRows.length) {
                return res.status(404).json({ result: 'error', message: 'קריאה לא נמצאה' });
            }
            const ticket = ticketRows[0];
            const isDirectUser = ticket.creator_username === user || ticket.handler_username === user;
            let isAuthorized = isDirectUser;
            if (!isAuthorized) {
                const editorRole = await getHelpdeskUserRole(pool, user);
                isAuthorized = canViewDepartmentTickets(editorRole, ticket.department);
            }
            if (!isAuthorized) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה לצפות בהערות קריאה זו' });
            }

            const [noteRows] = await pool.query(
                'SELECT `id`, `ticket_id`, `author_username`, `note_text`, `attachment_url`, `created_at` FROM `helpdesk_notes` WHERE `ticket_id` = ? ORDER BY `created_at` ASC',
                [ticketId]
            );
            const notes = noteRows.map((r) => ({
                id: r.id,
                ticketId: r.ticket_id,
                authorUsername: r.author_username,
                noteText: r.note_text,
                attachmentUrl: r.attachment_url || null,
                createdAt: r.created_at instanceof Date ? r.created_at.toISOString() : String(r.created_at || '')
            }));
            return res.json({ result: 'success', notes });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to load notes';
            console.error('[HELPDESK] Load notes error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת ההערות' });
        }
    });

    // PUT /helpdesk/tickets/:id/status - Change ticket status
    app.put(['/helpdesk/tickets/:id/status', '/notify/helpdesk/tickets/:id/status'], requireUser, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const ticketId = toPositiveInteger(req.params && req.params.id, 0);
        if (!ticketId) {
            return res.status(400).json({ result: 'error', message: 'מזהה קריאה לא תקין' });
        }
        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const status = toTrimmedString(body.status || '');
        if (!status) {
            return res.status(400).json({ result: 'error', message: 'סטטוס לא תקין' });
        }

        try {
            await getTablesReady();
            const [ticketRows] = await pool.query(
                'SELECT `id`, `title`, `creator_username`, `handler_username`, `department`, `status` FROM `helpdesk_tickets` WHERE `id` = ?',
                [ticketId]
            );
            if (!ticketRows.length) {
                return res.status(404).json({ result: 'error', message: 'קריאה לא נמצאה' });
            }
            const ticket = ticketRows[0];
            // Allow creator, assigned handler, or Editor/Admin of the same department to change status
            let isAuthorized = ticket.creator_username === user || ticket.handler_username === user;
            if (!isAuthorized) {
                const editorRole = await getHelpdeskUserRole(pool, user);
                isAuthorized = canManageDepartmentTickets(editorRole, ticket.department);
            }
            if (!isAuthorized) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה לשנות את הסטטוס' });
            }
            const departmentStatusLookup = await getDepartmentStatusLookupByName(pool, [ticket.department]);
            const departmentStatuses = departmentStatusLookup.get(ticket.department) || cloneDefaultHelpdeskTicketStatuses();
            if (!departmentStatuses.some((entry) => entry.key === status)) {
                return res.status(400).json({ result: 'error', message: 'סטטוס לא תקין למחלקה זו' });
            }

            const previousStatus = ticket.status;
            await pool.execute(
                'UPDATE `helpdesk_tickets` SET `status` = ? WHERE `id` = ?',
                [status, ticketId]
            );
            // Record status change in history (awaited so the entry is visible when client refreshes)
            try {
                await pool.execute(
                    'INSERT INTO `helpdesk_status_history` (`ticket_id`, `old_status`, `new_status`, `changed_by`) VALUES (?, ?, ?, ?)',
                    [ticketId, previousStatus || null, status, user]
                );
            } catch (histErr) {
                console.error('[HELPDESK] Insert status history error:', histErr && histErr.message ? histErr.message : histErr);
            }

            // Notify creator and/or handler of the status change under 'מוקד איחוד' chat
            if (typeof sendPushNotificationToUser === 'function') {
                const statusLabel = getTicketStatusLabel(departmentStatuses, status);
                const ticketTitle = toTrimmedString(ticket.title || '');
                const statusMsgText = `Ticket #${ticketId}${ticketTitle ? ' - ' + ticketTitle : ''}: סטטוס → ${statusLabel}`;
                const statusNotifData = {
                    title: 'מוקד איחוד',
                    body: { shortText: statusMsgText, longText: statusMsgText },
                    data: { type: 'helpdesk_ticket', ticketId: String(ticketId), messageText: statusMsgText }
                };
                const statusMsgId = `helpdesk-status-${ticketId}-${Date.now()}`;
                const statusNotifOpts = { messageId: statusMsgId, skipBadge: false, singlePerUser: true, allowSecondAttempt: false };
                const toNotify = [...new Set([ticket.creator_username, ticket.handler_username].filter(Boolean))];
                for (const recipient of toNotify) {
                    if (recipient === user) continue; // skip self
                    void sendPushNotificationToUser(recipient, statusNotifData, 'מוקד איחוד', statusNotifOpts).catch((err) => {
                        console.warn('[HELPDESK] Status change push failed:', err && err.message ? err.message : err);
                    });
                }
            }

            return res.json({ result: 'success' });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to update status';
            console.error('[HELPDESK] Update status error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בעדכון הסטטוס' });
        }
    });

    // GET /helpdesk/tickets/:id/history - Get status change history for a ticket
    registerReadRoute(app, ['/helpdesk/tickets/:id/history', '/notify/helpdesk/tickets/:id/history'], requireUser, helpdeskRateLimit(30, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const ticketId = toPositiveInteger(req.params && req.params.id, 0);
        if (!ticketId) {
            return res.status(400).json({ result: 'error', message: 'מזהה קריאה לא תקין' });
        }

        try {
            await getTablesReady();
            // Verify the ticket exists and the user is authorized
            const [ticketRows] = await pool.query(
                'SELECT `id`, `creator_username`, `handler_username`, `department`, `status`, `created_at` FROM `helpdesk_tickets` WHERE `id` = ?',
                [ticketId]
            );
            if (!ticketRows.length) {
                return res.status(404).json({ result: 'error', message: 'קריאה לא נמצאה' });
            }
            const ticket = ticketRows[0];
            const isDirectUser = ticket.creator_username === user || ticket.handler_username === user;
            let isAuthorized = isDirectUser;
            if (!isAuthorized) {
                const editorRole = await getHelpdeskUserRole(pool, user);
                isAuthorized = canViewDepartmentTickets(editorRole, ticket.department);
            }
            if (!isAuthorized) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה לצפות בהיסטוריית הקריאה' });
            }

            const [historyRows] = await pool.query(
                'SELECT `id`, `ticket_id`, `old_status`, `new_status`, `changed_by`, `created_at` FROM `helpdesk_status_history` WHERE `ticket_id` = ? ORDER BY `created_at` DESC',
                [ticketId]
            );
            let history = historyRows.map((r) => ({
                id: r.id,
                ticketId: r.ticket_id,
                oldStatus: r.old_status || null,
                newStatus: r.new_status,
                changedBy: r.changed_by,
                createdAt: r.created_at instanceof Date ? r.created_at.toISOString() : String(r.created_at || '')
            }));
            // If no history rows exist (e.g. ticket predates history tracking or insert failed),
            // synthesize a creation entry so the timeline is never empty.
            if (history.length === 0) {
                const createdAt = ticket.created_at instanceof Date
                    ? ticket.created_at.toISOString()
                    : String(ticket.created_at || '');
                history = [{
                    id: 0,
                    ticketId: ticketId,
                    oldStatus: null,
                    newStatus: 'open',
                    changedBy: ticket.creator_username,
                    createdAt
                }];
            }
            return res.json({ result: 'success', history });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to load history';
            console.error('[HELPDESK] Load history error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת ההיסטוריה' });
        }
    });

    // GET /helpdesk/tickets/:id/handler-history - Get handler assignment history for a ticket
    // Accessible to the ticket creator, assigned handler, and any helpdesk user in the same department.
    registerReadRoute(app, ['/helpdesk/tickets/:id/handler-history', '/notify/helpdesk/tickets/:id/handler-history'], requireUser, helpdeskRateLimit(30, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const ticketId = toPositiveInteger(req.params && req.params.id, 0);
        if (!ticketId) {
            return res.status(400).json({ result: 'error', message: 'מזהה קריאה לא תקין' });
        }

        try {
            await getTablesReady();
            const [ticketRows] = await pool.query(
                'SELECT `id`, `creator_username`, `handler_username`, `department` FROM `helpdesk_tickets` WHERE `id` = ?',
                [ticketId]
            );
            if (!ticketRows.length) {
                return res.status(404).json({ result: 'error', message: 'קריאה לא נמצאה' });
            }
            const ticket = ticketRows[0];
            const isDirectUser = ticket.creator_username === user || ticket.handler_username === user;
            let isAuthorized = isDirectUser;
            if (!isAuthorized) {
                const editorRole = await getHelpdeskUserRole(pool, user);
                isAuthorized = canViewDepartmentTickets(editorRole, ticket.department);
            }
            if (!isAuthorized) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה לצפות בהיסטוריית המטפלים' });
            }

            const [historyRows] = await pool.query(
                'SELECT `id`, `ticket_id`, `old_handler`, `new_handler`, `changed_by`, `created_at` FROM `helpdesk_handler_history` WHERE `ticket_id` = ? ORDER BY `created_at` DESC',
                [ticketId]
            );
            const history = historyRows.map((r) => ({
                id: r.id,
                ticketId: r.ticket_id,
                oldHandler: r.old_handler || null,
                newHandler: r.new_handler || null,
                changedBy: r.changed_by,
                createdAt: r.created_at instanceof Date ? r.created_at.toISOString() : String(r.created_at || '')
            }));
            return res.json({ result: 'success', history });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to load handler history';
            console.error('[HELPDESK] Load handler history error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת היסטוריית המטפלים' });
        }
    });

    // GET /helpdesk/users - Admin: list all helpdesk_users; Editor: list users in own department
    registerReadRouteWithPostAlias(app, ['/helpdesk/users', '/notify/helpdesk/users'], ['/helpdesk/users/list', '/notify/helpdesk/users/list'], requireUser, helpdeskReadIpRateLimit, helpdeskRateLimit(20, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        const departmentQuery = req.query && req.query.department;
        const requestedDepartment = decodeQueryText(
            Array.isArray(departmentQuery) ? departmentQuery[0] : departmentQuery
        );
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }

        // Runs a helpdesk_users query, with or without the Subscribe JOIN.
        // Falls back to the no-JOIN variant if Subscribe is inaccessible
        // (e.g. different database, missing table/column — errno 1146 / 1054).
        async function queryUsers(withJoin, sql, params) {
            try {
                const [rows] = params ? await pool.query(sql, params) : await pool.query(sql);
                return rows;
            } catch (err) {
                const errMessage = toTrimmedString(err && (err.sqlMessage || err.message || '')).toLowerCase();
                const subscribeTableMentioned = /\bsubscribe\b/.test(errMessage);
                const joinUnavailable = err && (
                    err.errno === 1146 || // table missing
                    err.errno === 1054 || // column missing
                    err.errno === 1142 || // SELECT denied for table
                    err.errno === 1044 || // db access denied
                    err.errno === 1045 || // auth denied
                    subscribeTableMentioned
                );
                if (withJoin && joinUnavailable) {
                    console.warn('[HELPDESK] Subscribe JOIN unavailable (errno ' + err.errno + '), retrying without JOIN');
                    return null; // signal: retry without JOIN
                }
                throw err;
            }
        }

        async function loadUsersRows(editorRole, departmentFilter, withStatusColumn) {
            const statusSelectWithJoin = withStatusColumn ? 'hu.`status`' : '\'Active\' AS `status`';
            const statusSelectNoJoin = withStatusColumn ? '`status`' : '\'Active\' AS `status`';
            const adminWithDepartment = Boolean(editorRole.role === 'Admin' && departmentFilter);
            const ownedDepartments = editorRole.departments && editorRole.departments.length
                ? editorRole.departments
                : [editorRole.department];
            const usersDepartment = editorRole.role === 'Admin'
                ? (departmentFilter || '')
                : (departmentFilter || editorRole.department);
            const shouldFilterDepartment = adminWithDepartment || editorRole.role !== 'Admin';
            const params = shouldFilterDepartment ? [usersDepartment] : null;

            if (editorRole.role !== 'Admin' && departmentFilter && !ownedDepartments.includes(departmentFilter)) {
                const error = new Error('אין הרשאה למחלקה זו');
                error.statusCode = 403;
                throw error;
            }

            const withJoinSql = shouldFilterDepartment
                ? `SELECT DISTINCT hu.\`id\`, hu.\`username\`, hu.\`role\`, hu.\`department\`, ${statusSelectWithJoin}, hu.\`created_at\`, NULLIF(TRIM(s.\`FullName\`), '') AS \`full_name\` FROM \`helpdesk_users\` hu INNER JOIN \`helpdesk_user_departments\` hud ON hud.\`user_id\` = hu.\`id\` AND hud.\`department\` = ? LEFT JOIN \`Subscribe\` s ON s.\`User\` COLLATE utf8mb4_unicode_ci = hu.\`username\` ORDER BY hu.\`username\``
                : `SELECT hu.\`id\`, hu.\`username\`, hu.\`role\`, hu.\`department\`, ${statusSelectWithJoin}, hu.\`created_at\`, NULLIF(TRIM(s.\`FullName\`), '') AS \`full_name\` FROM \`helpdesk_users\` hu LEFT JOIN \`Subscribe\` s ON s.\`User\` COLLATE utf8mb4_unicode_ci = hu.\`username\` ORDER BY hu.\`department\`, hu.\`username\``;

            let rows = await queryUsers(true, withJoinSql, params);
            if (rows !== null) return rows;

            const noJoinSql = shouldFilterDepartment
                ? `SELECT DISTINCT hu.\`id\`, hu.\`username\`, hu.\`role\`, hu.\`department\`, ${statusSelectNoJoin}, hu.\`created_at\`, NULL AS \`full_name\` FROM \`helpdesk_users\` hu INNER JOIN \`helpdesk_user_departments\` hud ON hud.\`user_id\` = hu.\`id\` AND hud.\`department\` = ? ORDER BY hu.\`username\``
                : `SELECT \`id\`, \`username\`, \`role\`, \`department\`, ${statusSelectNoJoin}, \`created_at\`, NULL AS \`full_name\` FROM \`helpdesk_users\` ORDER BY \`department\`, \`username\``;
            [rows] = params ? await pool.query(noJoinSql, params) : await pool.query(noJoinSql);
            return rows;
        }

        try {
            await getTablesReady();
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole) {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה' });
            }

            let rows;
            try {
                rows = await loadUsersRows(editorRole, requestedDepartment, true);
            } catch (err) {
                if (!isMissingHelpdeskUsersStatusColumnError(err)) throw err;
                const added = await tryAddHelpdeskUsersStatusColumn(pool);
                rows = added
                    ? await loadUsersRows(editorRole, requestedDepartment, true)
                    : await loadUsersRows(editorRole, requestedDepartment, false);
            }

            const users = (Array.isArray(rows) ? rows : []).map((r) => ({
                id: r.id,
                username: r.username,
                fullName: r.full_name || null,
                role: r.role,
                department: r.department,
                status: normalizeHelpdeskUserStatus(r.status),
                createdAt: r.created_at instanceof Date ? r.created_at.toISOString() : String(r.created_at || ''),
                departments: [] // filled below
            }));

            // Enrich each user with their multi-department list in one query.
            if (users.length > 0) {
                const userIds = users.map((u) => u.id);
                try {
                    const placeholders = userIds.map(() => '?').join(', ');
                    const [deptRows] = await pool.query(
                        `SELECT \`user_id\`, \`department\` FROM \`helpdesk_user_departments\` WHERE \`user_id\` IN (${placeholders}) ORDER BY \`department\``,
                        userIds
                    );
                    const deptsByUserId = {};
                    for (const dr of deptRows) {
                        if (!deptsByUserId[dr.user_id]) deptsByUserId[dr.user_id] = [];
                        deptsByUserId[dr.user_id].push(dr.department);
                    }
                    for (const u of users) {
                        const depts = deptsByUserId[u.id];
                        u.departments = depts && depts.length ? depts : (u.department ? [u.department] : []);
                    }
                } catch (deptErr) {
                    // helpdesk_user_departments table may not exist on first startup;
                    // fall back to single-department from helpdesk_users.
                    for (const u of users) {
                        u.departments = u.department ? [u.department] : [];
                    }
                }
            }

            return res.json({ result: 'success', users });
        } catch (error) {
            if (error && error.statusCode === 403) {
                return res.status(403).json({ result: 'error', message: error.message || 'אין הרשאה' });
            }
            const message = error && error.message ? error.message : 'Failed to load users';
            console.error('[HELPDESK] Load users error (errno ' + (error && error.errno) + '):', message);
            return res.status(500).json({
                result: 'error',
                success: false,
                users: [],
                data: [],
                message: message || 'שגיאה בטעינת המשתמשים'
            });
        }
    });

    // POST /helpdesk/users - Admin: add a user to helpdesk_users
    app.post(['/helpdesk/users', '/notify/helpdesk/users'], requireUser, helpdeskAdminMutationIpRateLimit, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const targetUsername = toTrimmedString(body.username || '');
        const role = toTrimmedString(body.role || '');
        const status = toTrimmedString(body.status || 'Active');

        // Accept multi-department (preferred) or fall back to single department field.
        const rawDepartments = Array.isArray(body.departments) ? body.departments
            : (body.department ? [body.department] : []);
        const departments = rawDepartments.map((d) => toTrimmedString(d)).filter(Boolean);
        // Use first department as the legacy primary department column.
        const primaryDepartment = departments[0] || '';

        if (!targetUsername) return res.status(400).json({ result: 'error', message: 'יש להזין שם משתמש' });
        if (!VALID_ROLES.includes(role)) return res.status(400).json({ result: 'error', message: 'תפקיד לא תקין' });
        if (!['Active', 'Inactive'].includes(status)) return res.status(400).json({ result: 'error', message: 'סטטוס לא תקין' });
        if (departments.length === 0) return res.status(400).json({ result: 'error', message: 'יש לבחור לפחות מחלקה אחת' });

        try {
            await getTablesReady();
            const allDepts = await getActiveDepartments(pool);
            const allDeptNames = new Set(allDepts.map((d) => d.name));
            const invalidDept = departments.find((d) => !allDeptNames.has(d));
            if (invalidDept) return res.status(400).json({ result: 'error', message: `מחלקה לא תקינה: ${invalidDept}` });
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'רק מנהל יכול להוסיף משתמשים' });
            }

            const conn = await pool.getConnection();
            try {
                await conn.beginTransaction();
                let insertResult;
                try {
                    [insertResult] = await conn.execute(
                        'INSERT INTO `helpdesk_users` (`username`, `role`, `department`, `status`) VALUES (?, ?, ?, ?) ON DUPLICATE KEY UPDATE `role` = VALUES(`role`), `department` = VALUES(`department`), `status` = VALUES(`status`)',
                        [targetUsername, role, primaryDepartment, status]
                    );
                } catch (err) {
                    if (!isMissingHelpdeskUsersStatusColumnError(err)) throw err;
                    const added = await tryAddHelpdeskUsersStatusColumn(pool);
                    if (added) {
                        [insertResult] = await conn.execute(
                            'INSERT INTO `helpdesk_users` (`username`, `role`, `department`, `status`) VALUES (?, ?, ?, ?) ON DUPLICATE KEY UPDATE `role` = VALUES(`role`), `department` = VALUES(`department`), `status` = VALUES(`status`)',
                            [targetUsername, role, primaryDepartment, status]
                        );
                    } else {
                        [insertResult] = await conn.execute(
                            'INSERT INTO `helpdesk_users` (`username`, `role`, `department`) VALUES (?, ?, ?) ON DUPLICATE KEY UPDATE `role` = VALUES(`role`), `department` = VALUES(`department`)',
                            [targetUsername, role, primaryDepartment]
                        );
                    }
                }
                // Resolve the user id (INSERT gives insertId; ON DUPLICATE KEY gives 0 — look up).
                let userId = insertResult.insertId;
                if (!userId) {
                    const [idRows] = await conn.query('SELECT `id` FROM `helpdesk_users` WHERE `username` = ? LIMIT 1', [targetUsername]);
                    userId = idRows.length ? idRows[0].id : null;
                }
                if (userId) {
                    await setUserDepartments(conn, userId, departments);
                }
                await conn.commit();
            } catch (err) {
                await conn.rollback();
                throw err;
            } finally {
                conn.release();
            }
            return res.status(201).json({ result: 'success' });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to add user';
            console.error('[HELPDESK] Add user error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בהוספת המשתמש' });
        }
    });

    // DELETE /helpdesk/users/:username - Admin: remove a user from helpdesk_users
    app.delete(['/helpdesk/users/:username', '/notify/helpdesk/users/:username'], requireUser, helpdeskAdminMutationIpRateLimit, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const targetUsername = toTrimmedString(req.params && req.params.username || '');
        if (!targetUsername) {
            return res.status(400).json({ result: 'error', message: 'יש לציין שם משתמש' });
        }
        try {
            await getTablesReady();
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'רק מנהל יכול להסיר משתמשים' });
            }
            await pool.execute('DELETE FROM `helpdesk_users` WHERE `username` = ?', [targetUsername]);
            return res.json({ result: 'success' });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to remove user';
            console.error('[HELPDESK] Remove user error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בהסרת המשתמש' });
        }
    });

    // PUT /helpdesk/users/:id - Admin: update a helpdesk user's details
    app.put(['/helpdesk/users/:id', '/notify/helpdesk/users/:id'], requireUser, helpdeskAdminMutationIpRateLimit, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const targetId = toPositiveInteger(req.params && req.params.id, null);
        if (!targetId) {
            return res.status(400).json({ result: 'error', message: 'מזהה משתמש לא תקין' });
        }
        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const targetUsername = toTrimmedString(body.username || '');
        const role = toTrimmedString(body.role || '');
        const status = toTrimmedString(body.status || '');

        // Accept multi-department (preferred) or fall back to single department field.
        const rawDepartments = Array.isArray(body.departments) ? body.departments
            : (body.department ? [body.department] : []);
        const departments = rawDepartments.map((d) => toTrimmedString(d)).filter(Boolean);
        const primaryDepartment = departments[0] || '';

        if (!targetUsername) return res.status(400).json({ result: 'error', message: 'יש להזין שם משתמש' });
        if (!VALID_ROLES.includes(role)) return res.status(400).json({ result: 'error', message: 'תפקיד לא תקין' });
        if (!['Active', 'Inactive'].includes(status)) return res.status(400).json({ result: 'error', message: 'סטטוס לא תקין' });
        if (departments.length === 0) return res.status(400).json({ result: 'error', message: 'יש לבחור לפחות מחלקה אחת' });

        let updateStage = 'prepare';
        try {
            updateStage = 'initialize helpdesk tables';
            await getTablesReady();
            updateStage = 'validate departments';
            const allDepts = await getActiveDepartments(pool);
            const allDeptNames = new Set(allDepts.map((d) => d.name));
            const invalidDept = departments.find((d) => !allDeptNames.has(d));
            if (invalidDept) return res.status(400).json({ result: 'error', message: `מחלקה לא תקינה: ${invalidDept}` });
            updateStage = 'authorize administrator';
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'רק מנהל יכול לעדכן משתמשים' });
            }

            updateStage = 'ensure user-department table';
            await ensureHelpdeskUserDepartmentsTable(pool);
            const conn = await pool.getConnection();
            try {
                updateStage = 'begin user update transaction';
                await conn.beginTransaction();
                let updateResult;
                try {
                    updateStage = 'update helpdesk user record';
                    [updateResult] = await conn.execute(
                        'UPDATE `helpdesk_users` SET `username` = ?, `role` = ?, `department` = ?, `status` = ? WHERE `id` = ?',
                        [targetUsername, role, primaryDepartment, status, targetId]
                    );
                } catch (err) {
                    if (!isMissingHelpdeskUsersStatusColumnError(err)) throw err;
                    const added = await tryAddHelpdeskUsersStatusColumn(pool);
                    if (added) {
                        [updateResult] = await conn.execute(
                            'UPDATE `helpdesk_users` SET `username` = ?, `role` = ?, `department` = ?, `status` = ? WHERE `id` = ?',
                            [targetUsername, role, primaryDepartment, status, targetId]
                        );
                    } else {
                        [updateResult] = await conn.execute(
                            'UPDATE `helpdesk_users` SET `username` = ?, `role` = ?, `department` = ? WHERE `id` = ?',
                            [targetUsername, role, primaryDepartment, targetId]
                        );
                    }
                }
                updateStage = 'replace user department assignments';
                if (updateResult.affectedRows === 0) {
                    const [existingRows] = await conn.query(
                        'SELECT `id` FROM `helpdesk_users` WHERE `id` = ? LIMIT 1',
                        [targetId]
                    );
                    if (existingRows.length === 0) {
                        await conn.rollback();
                        return res.status(404).json({ result: 'error', message: 'משתמש לא נמצא' });
                    }
                }
                await setUserDepartments(conn, targetId, departments);
                updateStage = 'commit user update';
                await conn.commit();
            } catch (err) {
                await conn.rollback();
                throw err;
            } finally {
                conn.release();
            }
            return res.json({ result: 'success' });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to update user';
            console.error('[HELPDESK] Update user error:', {
                stage: updateStage,
                code: error && error.code,
                errno: error && error.errno,
                sqlState: error && error.sqlState,
                message
            });
            if (error && error.code === 'ER_DUP_ENTRY') {
                return res.status(409).json({ result: 'error', message: 'שם המשתמש כבר קיים' });
            }
            return res.status(500).json({ result: 'error', message: 'שגיאה בעדכון המשתמש' });
        }
    });

    // PATCH /helpdesk/users/:id/status - Admin: toggle user status (Active <-> Inactive)
    app.patch(['/helpdesk/users/:id/status', '/notify/helpdesk/users/:id/status'], requireUser, helpdeskAdminMutationIpRateLimit, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) {
            return res.status(401).json({ result: 'error', message: 'Authentication required' });
        }
        const targetId = toPositiveInteger(req.params && req.params.id, null);
        if (!targetId) {
            return res.status(400).json({ result: 'error', message: 'מזהה משתמש לא תקין' });
        }
        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const newStatus = toTrimmedString(body.status || '');
        if (!['Active', 'Inactive'].includes(newStatus)) {
            return res.status(400).json({ result: 'error', message: 'סטטוס לא תקין' });
        }

        try {
            await getTablesReady();
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'רק מנהל יכול לשנות סטטוס משתמשים' });
            }
            let result;
            try {
                [result] = await pool.execute(
                    'UPDATE `helpdesk_users` SET `status` = ? WHERE `id` = ?',
                    [newStatus, targetId]
                );
            } catch (err) {
                if (!isMissingHelpdeskUsersStatusColumnError(err)) throw err;
                const added = await tryAddHelpdeskUsersStatusColumn(pool);
                if (added) {
                    [result] = await pool.execute(
                        'UPDATE `helpdesk_users` SET `status` = ? WHERE `id` = ?',
                        [newStatus, targetId]
                    );
                } else {
                    const unavailableError = new Error('Helpdesk user status column is unavailable');
                    unavailableError.httpStatus = 503;
                    throw unavailableError;
                }
            }
            if (result.affectedRows === 0) {
                return res.status(404).json({ result: 'error', message: 'משתמש לא נמצא' });
            }
            return res.json({ result: 'success' });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to update user status';
            console.error('[HELPDESK] Update user status error:', message);
            if (error && error.httpStatus === 503) {
                return res.status(503).json({ result: 'error', message: 'לא ניתן לעדכן סטטוס משתמש כרגע' });
            }
            return res.status(500).json({ result: 'error', message: 'שגיאה בעדכון סטטוס המשתמש' });
        }
    });

    // GET /helpdesk/departments/active - Public: list active departments (for dept picker)
    registerReadRoute(app, ['/helpdesk/departments/active', '/notify/helpdesk/departments/active'], requireUser, helpdeskRateLimit(30, 60 * 1000), async (_req, res) => {
        try {
            await getTablesReady();
            const depts = await enrichDepartmentsWithTicketStatuses(pool, await getActiveDepartments(pool));
            return res.json({ result: 'success', departments: depts });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to load departments';
            console.error('[HELPDESK] List active departments error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת המחלקות' });
        }
    });

    // GET /helpdesk/departments/:department/ticket-form - authenticated users: get department ticket form config
    registerReadRoute(app, ['/helpdesk/departments/:department/ticket-form', '/notify/helpdesk/departments/:department/ticket-form'], requireUser, helpdeskRateLimit(30, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) return res.status(401).json({ result: 'error', message: 'Authentication required' });
        const department = toTrimmedString(decodeURIComponent(req.params && req.params.department || ''));
        if (!department) return res.status(400).json({ result: 'error', message: 'מחלקה לא תקינה' });

        try {
            await getTablesReady();
            const [rows] = await pool.query(
                'SELECT `name`, `status`, `ticket_form_config` FROM `helpdesk_departments` WHERE `name` = ? LIMIT 1',
                [department]
            );
            if (!rows.length || rows[0].status !== 'active') {
                return res.status(404).json({ result: 'error', message: 'מחלקה לא נמצאה' });
            }
            const parsedConfig = parseDepartmentTicketFormConfigDetails(rows[0].ticket_form_config);
            const departmentStatuses = await getDepartmentStatusLookupByName(pool, [rows[0].name]);
            return res.json({
                result: 'success',
                department: rows[0].name,
                fields: parsedConfig.fields,
                initialForm: parsedConfig.initialForm,
                ticketStatuses: departmentStatuses.get(rows[0].name) || cloneDefaultHelpdeskTicketStatuses()
            });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to load ticket form';
            console.error('[HELPDESK] Load department ticket form error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת טופס המחלקה' });
        }
    });

    // GET /helpdesk/departments - Admin: list all departments (including inactive)
    registerReadRouteWithPostAlias(app, ['/helpdesk/departments', '/notify/helpdesk/departments'], ['/helpdesk/departments/list', '/notify/helpdesk/departments/list'], requireUser, helpdeskRateLimit(30, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) return res.status(401).json({ result: 'error', message: 'Authentication required' });
        try {
            await getTablesReady();
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה' });
            }
            const [rows] = await pool.query(
                'SELECT `id`, `name`, `icon`, `status`, `sort_order`, `ticket_form_config`, `created_at` FROM `helpdesk_departments` ORDER BY `sort_order`, `id`'
            );
            const departments = await enrichDepartmentsWithTicketStatuses(pool, rows.map((r) => ({
                id: r.id,
                name: r.name,
                icon: r.icon || null,
                status: r.status,
                sortOrder: r.sort_order,
                ticketForm: parseDepartmentTicketFormConfig(r.ticket_form_config),
                initialForm: parseDepartmentInitialFormVisibility(r.ticket_form_config),
                createdAt: r.created_at instanceof Date ? r.created_at.toISOString() : String(r.created_at || '')
            })));
            return res.json({ result: 'success', departments });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to load departments';
            console.error('[HELPDESK] List departments error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת המחלקות' });
        }
    });

    // POST /helpdesk/departments - Admin: add a department
    app.post(['/helpdesk/departments', '/notify/helpdesk/departments'], requireUser, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) return res.status(401).json({ result: 'error', message: 'Authentication required' });
        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const name = toTrimmedString(body.name || '');
        const icon = toTrimmedString(body.icon || '') || null;
        const status = toTrimmedString(body.status || 'active');
        const sortOrder = toNonNegativeInteger(body.sortOrder ?? body.sort_order, 0);
        const ticketForm = parseDepartmentTicketFormConfig(
            body.ticketForm !== undefined ? body.ticketForm : body.ticket_form_config
        );
        const initialForm = sanitizeInitialFormVisibility(
            body.initialForm !== undefined ? body.initialForm : body.initial_form
        );
        const rawTicketStatuses = body.ticketStatuses !== undefined ? body.ticketStatuses : body.ticket_statuses;

        if (!name) return res.status(400).json({ result: 'error', message: 'יש להזין שם מחלקה' });
        if (!['active', 'inactive'].includes(status)) return res.status(400).json({ result: 'error', message: 'סטטוס לא תקין' });

        try {
            await getTablesReady();
            const ticketStatuses = normalizeHelpdeskTicketStatuses(rawTicketStatuses);
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'רק מנהל יכול לנהל מחלקות' });
            }
            const conn = await pool.getConnection();
            try {
                await conn.beginTransaction();
                const [result] = await conn.execute(
                    'INSERT INTO `helpdesk_departments` (`name`, `icon`, `status`, `sort_order`, `ticket_form_config`) VALUES (?, ?, ?, ?, ?)',
                    [name, icon, status, sortOrder, serializeDepartmentTicketFormConfig(ticketForm, initialForm)]
                );
                await replaceDepartmentTicketStatuses(conn, result.insertId, name, ticketStatuses);
                await conn.commit();
                return res.status(201).json({ result: 'success', id: result.insertId });
            } catch (err) {
                await conn.rollback();
                throw err;
            } finally {
                conn.release();
            }
        } catch (error) {
            if (error && error.message && (error.message.startsWith('כל סטטוס') || error.message.startsWith('סטטוס כפול'))) {
                return res.status(400).json({ result: 'error', message: error.message });
            }
            if (error && error.code === 'ER_DUP_ENTRY') {
                return res.status(409).json({ result: 'error', message: 'מחלקה בשם זה כבר קיימת' });
            }
            const message = error && error.message ? error.message : 'Failed to add department';
            console.error('[HELPDESK] Add department error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בהוספת המחלקה' });
        }
    });

    // PUT /helpdesk/departments/:id - Admin: edit a department
    app.put(['/helpdesk/departments/:id', '/notify/helpdesk/departments/:id'], requireUser, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) return res.status(401).json({ result: 'error', message: 'Authentication required' });
        const deptId = toPositiveInteger(req.params && req.params.id, null);
        if (!deptId) return res.status(400).json({ result: 'error', message: 'מזהה מחלקה לא תקין' });

        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const name = toTrimmedString(body.name || '');
        const icon = body.icon !== undefined ? (toTrimmedString(body.icon) || null) : undefined;
        const status = body.status !== undefined ? toTrimmedString(body.status) : undefined;
        const sortOrder = (body.sortOrder !== undefined || body.sort_order !== undefined)
            ? toNonNegativeInteger(body.sortOrder ?? body.sort_order, 0)
            : undefined;
        const ticketForm = (body.ticketForm !== undefined || body.ticket_form_config !== undefined)
            ? parseDepartmentTicketFormConfig(body.ticketForm !== undefined ? body.ticketForm : body.ticket_form_config)
            : undefined;
        const initialForm = (body.initialForm !== undefined || body.initial_form !== undefined)
            ? sanitizeInitialFormVisibility(body.initialForm !== undefined ? body.initialForm : body.initial_form)
            : undefined;
        const rawTicketStatuses = body.ticketStatuses !== undefined ? body.ticketStatuses : body.ticket_statuses;

        if (status !== undefined && !['active', 'inactive'].includes(status)) {
            return res.status(400).json({ result: 'error', message: 'סטטוס לא תקין' });
        }

        try {
            await getTablesReady();
            const ticketStatuses = (body.ticketStatuses !== undefined || body.ticket_statuses !== undefined)
                ? normalizeHelpdeskTicketStatuses(rawTicketStatuses)
                : undefined;
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'רק מנהל יכול לנהל מחלקות' });
            }

            const conn = await pool.getConnection();
            try {
                await conn.beginTransaction();
                const [existingRows] = await conn.query(
                    'SELECT `name`, `ticket_form_config` FROM `helpdesk_departments` WHERE `id` = ? LIMIT 1',
                    [deptId]
                );
                if (!existingRows.length) {
                    await conn.rollback();
                    return res.status(404).json({ result: 'error', message: 'מחלקה לא נמצאה' });
                }
                const existingDepartment = existingRows[0];
                const setClauses = [];
                const params = [];
                if (name) { setClauses.push('`name` = ?'); params.push(name); }
                if (icon !== undefined) { setClauses.push('`icon` = ?'); params.push(icon); }
                if (status !== undefined) { setClauses.push('`status` = ?'); params.push(status); }
                if (sortOrder !== undefined) { setClauses.push('`sort_order` = ?'); params.push(sortOrder); }
                if (ticketForm !== undefined || initialForm !== undefined) {
                    const parsedExisting = parseDepartmentTicketFormConfigDetails(existingDepartment.ticket_form_config);
                    const nextTicketForm = ticketForm !== undefined ? ticketForm : parsedExisting.fields;
                    const nextInitialForm = initialForm !== undefined ? initialForm : parsedExisting.initialForm;
                    setClauses.push('`ticket_form_config` = ?');
                    params.push(serializeDepartmentTicketFormConfig(nextTicketForm, nextInitialForm));
                }
                if (!setClauses.length && ticketStatuses === undefined) {
                    await conn.rollback();
                    return res.status(400).json({ result: 'error', message: 'לא הועברו שדות לעדכון' });
                }
                if (setClauses.length) {
                    params.push(deptId);
                    const [result] = await conn.execute(
                        `UPDATE \`helpdesk_departments\` SET ${setClauses.join(', ')} WHERE \`id\` = ?`,
                        params
                    );
                    if (result.affectedRows === 0) {
                        await conn.rollback();
                        return res.status(404).json({ result: 'error', message: 'מחלקה לא נמצאה' });
                    }
                    if (name && name !== existingDepartment.name) {
                        await conn.execute(
                            'UPDATE `helpdesk_tickets` SET `department` = ? WHERE `department` = ?',
                            [name, existingDepartment.name]
                        );
                        await conn.execute(
                            'UPDATE `helpdesk_user_departments` SET `department` = ? WHERE `department` = ?',
                            [name, existingDepartment.name]
                        );
                        await conn.execute(
                            'UPDATE `helpdesk_users` SET `department` = ? WHERE `department` = ?',
                            [name, existingDepartment.name]
                        );
                    }
                }
                if (ticketStatuses !== undefined) {
                    await replaceDepartmentTicketStatuses(
                        conn,
                        deptId,
                        name || existingDepartment.name,
                        ticketStatuses
                    );
                }
                await conn.commit();
                return res.json({ result: 'success' });
            } catch (err) {
                await conn.rollback();
                throw err;
            } finally {
                conn.release();
            }
        } catch (error) {
            if (error && error.message && (error.message.startsWith('כל סטטוס') || error.message.startsWith('סטטוס כפול'))) {
                return res.status(400).json({ result: 'error', message: error.message });
            }
            if (error && error.code === 'ER_DUP_ENTRY') {
                return res.status(409).json({ result: 'error', message: 'מחלקה בשם זה כבר קיימת' });
            }
            const message = error && error.message ? error.message : 'Failed to update department';
            console.error('[HELPDESK] Update department error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בעדכון המחלקה' });
        }
    });

    // DELETE /helpdesk/departments/:id - Admin: delete a department (blocked if tickets reference it)
    app.delete(['/helpdesk/departments/:id', '/notify/helpdesk/departments/:id'], requireUser, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) return res.status(401).json({ result: 'error', message: 'Authentication required' });
        const deptId = toPositiveInteger(req.params && req.params.id, null);
        if (!deptId) return res.status(400).json({ result: 'error', message: 'מזהה מחלקה לא תקין' });

        try {
            await getTablesReady();
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'רק מנהל יכול לנהל מחלקות' });
            }

            // Fetch the name before deleting so we can check ticket references
            const [deptRows] = await pool.query('SELECT `name` FROM `helpdesk_departments` WHERE `id` = ? LIMIT 1', [deptId]);
            if (!deptRows.length) return res.status(404).json({ result: 'error', message: 'מחלקה לא נמצאה' });
            const deptName = deptRows[0].name;

            // Block deletion if any tickets reference this department
            const [ticketCount] = await pool.query(
                'SELECT COUNT(*) AS cnt FROM `helpdesk_tickets` WHERE `department` = ?',
                [deptName]
            );
            const cnt = ticketCount[0] && ticketCount[0].cnt ? Number(ticketCount[0].cnt) : 0;
            if (cnt > 0) {
                return res.status(409).json({ result: 'error', message: `לא ניתן למחוק מחלקה שיש לה ${cnt} קריאות. שנה סטטוס ל-inactive במקום.` });
            }

            await pool.execute('DELETE FROM `helpdesk_departments` WHERE `id` = ?', [deptId]);
            return res.json({ result: 'success' });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to delete department';
            console.error('[HELPDESK] Delete department error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה במחיקת המחלקה' });
        }
    });

    // GET /helpdesk/departments/:id/permissions - Admin: list per-department ACL
    registerReadRouteWithPostAlias(app, ['/helpdesk/departments/:id/permissions', '/notify/helpdesk/departments/:id/permissions'], ['/helpdesk/departments/:id/permissions/list', '/notify/helpdesk/departments/:id/permissions/list'], requireUser, helpdeskAdminMutationIpRateLimit, helpdeskRateLimit(30, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) return res.status(401).json({ result: 'error', message: 'Authentication required' });
        const deptId = toPositiveInteger(req.params && req.params.id, null);
        if (!deptId) return res.status(400).json({ result: 'error', message: 'מזהה מחלקה לא תקין' });

        try {
            await getTablesReady();
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה' });
            }
            const permissions = await getDepartmentAllowedUsersWithRoles(pool, deptId);
            return res.json({ result: 'success', permissions });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to load permissions';
            console.error('[HELPDESK] Get department permissions error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת ההרשאות' });
        }
    });

    // POST /helpdesk/departments/:id/permissions - Admin: replace per-department ACL
    app.post(['/helpdesk/departments/:id/permissions', '/notify/helpdesk/departments/:id/permissions'], requireUser, helpdeskAdminMutationIpRateLimit, helpdeskRateLimit(10, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) return res.status(401).json({ result: 'error', message: 'Authentication required' });
        const deptId = toPositiveInteger(req.params && req.params.id, null);
        if (!deptId) return res.status(400).json({ result: 'error', message: 'מזהה מחלקה לא תקין' });

        const body = req.body && typeof req.body === 'object' ? req.body : {};
        const permissions = Array.isArray(body.permissions) ? body.permissions : [];

        try {
            await getTablesReady();
            const editorRole = await getHelpdeskUserRole(pool, user);
            if (!editorRole || editorRole.role !== 'Admin') {
                return res.status(403).json({ result: 'error', message: 'אין הרשאה' });
            }
            await setDepartmentPermissionsWithRoles(pool, deptId, permissions);
            return res.json({ result: 'success' });
        } catch (error) {
            if (error && error.message &&
                (error.message.startsWith('Invalid role') || error.message.startsWith('Each permission entry'))) {
                return res.status(400).json({ result: 'error', message: error.message });
            }
            const message = error && error.message ? error.message : 'Failed to set permissions';
            console.error('[HELPDESK] Set department permissions error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בשמירת ההרשאות' });
        }
    });

    // GET /helpdesk/user-departments - any authenticated helpdesk user
    registerReadRoute(app, ['/helpdesk/user-departments', '/notify/helpdesk/user-departments'], requireUser, helpdeskRateLimit(30, 60 * 1000), async (req, res) => {
        const user = toTrimmedString(req.resolvedUser || '');
        if (!user) return res.status(401).json({ result: 'error', message: 'Authentication required' });

        try {
            await getTablesReady();
            const helpdeskUser = await getHelpdeskUserRole(pool, user);
            const globalRole = helpdeskUser ? helpdeskUser.role : 'Editor';
            const departments = await enrichDepartmentsWithTicketStatuses(
                pool,
                await getUserPermittedDepartmentsWithRole(pool, user, globalRole)
            );
            return res.json({ result: 'success', departments });
        } catch (error) {
            const message = error && error.message ? error.message : 'Failed to load user departments';
            console.error('[HELPDESK] Get user departments error:', message);
            return res.status(500).json({ result: 'error', message: 'שגיאה בטעינת המחלקות' });
        }
    });
}

module.exports = {
    registerHelpdeskController,
    __test__: {
        getHelpdeskRoleDepartments,
        getHelpdeskUserRole,
        fullNameHasItDepartment,
        canViewDepartmentTickets,
        canManageDepartmentTickets,
        normalizeHelpdeskUserStatus,
        ensureHelpdeskUsersStatusColumn,
        createHelpdeskPool,
        ensureHelpdeskUserDepartmentsTable,
        getTicketStatusesByDepartmentIds,
        normalizeHelpdeskStatusKey,
        normalizeHelpdeskTicketStatuses,
        getDefaultTicketStatusKey,
        isTerminalTicketStatus
    }
};
