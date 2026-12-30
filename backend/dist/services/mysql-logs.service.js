"use strict";
var __importDefault = (this && this.__importDefault) || function (mod) {
    return (mod && mod.__esModule) ? mod : { "default": mod };
};
Object.defineProperty(exports, "__esModule", { value: true });
exports.MysqlLogsService = void 0;
exports.createMysqlLogsServiceFromEnv = createMysqlLogsServiceFromEnv;
const promise_1 = __importDefault(require("mysql2/promise"));
const mysql_tls_options_1 = require("../../utils/mysql-tls-options");
function toTrimmedString(value) {
    return String(value ?? '').trim();
}
function toPositiveInteger(value, fallbackValue) {
    const parsed = Number(value);
    if (!Number.isFinite(parsed) || parsed <= 0) {
        return fallbackValue;
    }
    return Math.floor(parsed);
}
function normalizePhone(value) {
    let text = toTrimmedString(value);
    if (!text)
        return '';
    // Group identifiers (e.g. "group:grp_xxx") must never be treated as phone numbers.
    // They contain hex digits that would be extracted into a meaningless number string.
    if (text.includes(':'))
        return '';
    // Strip non-digit characters (dashes, spaces, parentheses, etc.) for consistent matching
    text = text.replace(/\D/g, '');
    if (!text)
        return '';
    if (text.charAt(0) !== '0') {
        text = `0${text}`;
    }
    return text;
}
function normalizeGroupKey(value) {
    return toTrimmedString(value).toLowerCase();
}
function parseRecipientUsernames(recipientRawValue) {
    const parts = [];
    if (Array.isArray(recipientRawValue)) {
        recipientRawValue.forEach((value) => parts.push(toTrimmedString(value)));
    }
    else if (recipientRawValue && typeof recipientRawValue === 'object') {
        const record = recipientRawValue;
        const usernames = Array.isArray(record.usernames) ? record.usernames : (Array.isArray(record.users) ? record.users : []);
        usernames.forEach((value) => parts.push(toTrimmedString(value)));
    }
    else {
        const raw = toTrimmedString(recipientRawValue);
        if (!raw || raw.toLowerCase() === 'all' || raw === '*') {
            return [];
        }
        raw.split(',').forEach((value) => parts.push(toTrimmedString(value)));
    }
    const seen = new Set();
    const users = [];
    parts.forEach((part) => {
        const normalized = normalizePhone(part);
        if (!normalized || seen.has(normalized)) {
            return;
        }
        seen.add(normalized);
        users.push(normalized);
    });
    return users;
}
function parseRecipientsFromAuthJson(recipientAuthJsonRawValue) {
    const text = toTrimmedString(recipientAuthJsonRawValue);
    if (!text)
        return [];
    try {
        const parsed = JSON.parse(text);
        const addCandidate = (rawCandidate, target) => {
            const normalized = normalizePhone(rawCandidate);
            if (normalized) {
                target.add(normalized);
            }
        };
        const recipients = new Set();
        if (Array.isArray(parsed)) {
            parsed.forEach((item) => {
                if (item && typeof item === 'object') {
                    const record = item;
                    addCandidate(record.username ?? record.user, recipients);
                }
                else {
                    addCandidate(item, recipients);
                }
            });
            return Array.from(recipients);
        }
        if (parsed && typeof parsed === 'object') {
            const record = parsed;
            addCandidate(record.username ?? record.user, recipients);
            return Array.from(recipients);
        }
        addCandidate(parsed, recipients);
        return Array.from(recipients);
    }
    catch {
        return [];
    }
}
function parseFlexibleTimestamp(value) {
    if (value instanceof Date) {
        const timestamp = value.getTime();
        return Number.isFinite(timestamp) && timestamp > 0 ? timestamp : 0;
    }
    const numeric = Number(value);
    if (Number.isFinite(numeric) && numeric > 0) {
        return numeric;
    }
    const text = toTrimmedString(value);
    if (!text)
        return 0;
    const parsed = Date.parse(text);
    return Number.isFinite(parsed) && parsed > 0 ? parsed : 0;
}
function normalizeDateTimeForStorage(value) {
    const timestamp = parseFlexibleTimestamp(value);
    if (!timestamp || !Number.isFinite(timestamp)) {
        return new Date();
    }
    return new Date(Math.floor(timestamp / 1000) * 1000);
}
/**
 * Millisecond-precision variant used for the lifecycle timestamp columns
 * (`sentDateTime` / `receiveDateTime` / `readDateTime`, DATETIME(3)).
 * Falls back to the provided default when the value cannot be parsed.
 */
function normalizeLifecycleDateTimeForStorage(value, fallback) {
    const timestamp = parseFlexibleTimestamp(value);
    if (!timestamp || !Number.isFinite(timestamp)) {
        return fallback;
    }
    return new Date(timestamp);
}
function normalizeDateTimeKey(value) {
    const timestamp = parseFlexibleTimestamp(value);
    if (!timestamp || !Number.isFinite(timestamp)) {
        return '0';
    }
    return String(Math.floor(timestamp / 1000) * 1000);
}
function parseLogDetailsMap(detailsRawValue) {
    const detailsText = toTrimmedString(detailsRawValue);
    if (!detailsText)
        return {};
    try {
        const parsed = JSON.parse(detailsText);
        if (parsed && typeof parsed === 'object' && !Array.isArray(parsed)) {
            return Object.entries(parsed).reduce((acc, [key, value]) => {
                acc[String(key)] = toTrimmedString(value);
                return acc;
            }, {});
        }
    }
    catch {
        // Fallback to key=value parser.
    }
    return detailsText
        .split('|')
        .map((segment) => toTrimmedString(segment))
        .filter(Boolean)
        .reduce((acc, segment) => {
        const separatorIndex = segment.indexOf('=');
        if (separatorIndex <= 0) {
            return acc;
        }
        const key = toTrimmedString(segment.slice(0, separatorIndex));
        const value = toTrimmedString(segment.slice(separatorIndex + 1));
        if (!key) {
            return acc;
        }
        acc[key] = value;
        return acc;
    }, {});
}
function looksLikeGenericNotificationText(value) {
    const normalized = toTrimmedString(value)
        .toLowerCase()
        .replace(/[^a-z0-9]+/g, ' ')
        .trim();
    return !normalized || new Set([
        'new notification',
        'new message',
        'new alert',
        'work alert',
        'worker alert',
        'alert',
        'message'
    ]).has(normalized);
}
function resolveLogMessageBody(body, detailsMap, imageUrl, fileUrl) {
    const bodyText = toTrimmedString(body);
    if (bodyText && !looksLikeGenericNotificationText(bodyText)) {
        return bodyText;
    }
    const detailBody = [
        detailsMap.messageText,
        detailsMap.groupMessageText,
        detailsMap.body,
        detailsMap.caption,
        detailsMap.text,
        detailsMap.locationText,
        detailsMap.locationName,
        detailsMap.address,
        detailsMap.placeName
    ].map(toTrimmedString).find((text) => text && !looksLikeGenericNotificationText(text));
    if (detailBody) {
        return detailBody;
    }
    if (imageUrl)
        return 'Sent an image';
    if (fileUrl)
        return 'Sent a file';
    const hasLocation = toTrimmedString(detailsMap.location) ||
        toTrimmedString(detailsMap.locationUrl) ||
        toTrimmedString(detailsMap.latitude) ||
        toTrimmedString(detailsMap.longitude) ||
        toTrimmedString(detailsMap.lat) ||
        toTrimmedString(detailsMap.lng);
    if (hasLocation)
        return 'Location shared';
    return bodyText;
}
function resolveLogMessageId(explicitMsgId, detailsRawValue) {
    const direct = toTrimmedString(explicitMsgId);
    if (direct) {
        return direct;
    }
    const detailsMap = parseLogDetailsMap(detailsRawValue);
    return toTrimmedString(detailsMap.messageId ||
        detailsMap.message_id ||
        detailsMap.targetMessageId ||
        detailsMap.target_message_id);
}
function normalizeTableName(rawValue) {
    const fallback = 'Logs';
    const value = toTrimmedString(rawValue);
    if (!value)
        return fallback;
    if (!/^[A-Za-z0-9_]+$/.test(value)) {
        return fallback;
    }
    return value;
}
class MysqlLogsService {
    pool;
    tableName;
    insertQuery;
    imageUrlColumnReady = false;
    fileUrlColumnReady = false;
    seenTimeColumnReady = false;
    lifecycleTimestampColumnsReady = false;
    groupSenderNameColumnReady = false;
    dedupIndexReady = false;
    logsSequenceColumnReady = false;
    communityGroupsTablesReady = false;
    chatGroupsTablesReady = false;
    messageActivitiesTableReady = false;
    messageActivitiesLifecycleReady = false;
    messageActivitiesIdempotencyReady = false;
    serverStateTableReady = false;
    flutterPushRegistrationDebugTableReady = false;
    flutterPushRegistrationDebugActionColumnWidthReady = false;
    flutterPushRegistrationDebugFullResponseColumnReady = false;
    secretariesTableReady = false;
    botSessionsTableReady = false;
    // ── In-memory launch-data caches ──
    // `/community-group-configs` and `/user-chat-groups` are called on every
    // mobile app launch. Their backing tables change rarely, so cache the
    // fetched rows for a short TTL to avoid re-querying MySQL on every launch,
    // while still invalidating immediately whenever the data is written.
    static GROUPS_CACHE_TTL_MS = Math.max(0, Number(process.env.MYSQL_LOGS_GROUPS_CACHE_TTL_MS) || 30_000);
    communityGroupsCache = null;
    chatGroupsCache = null;
    invalidateCommunityGroupsCache() {
        this.communityGroupsCache = null;
    }
    invalidateChatGroupsCache() {
        this.chatGroupsCache = null;
    }
    constructor(config) {
        this.tableName = normalizeTableName(config.table);
        // 13 columns / 13 parameters — keep in sync with insertLog() and insertLogsBulk()
        this.insertQuery = `INSERT INTO \`${this.tableName}\` (\`DateTime\`, \`ToUser\`, \`From\`, \`MsgID\`, \`Message Preview\`, \`SuccessOrFailed\`, \`ErrorMessageOrSuccessCount\`, \`RecipientAuthJSON\`, \`ImageUrl\`, \`FileUrl\`, \`GroupSenderName\`, \`sentDateTime\`, \`receiveDateTime\`)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`;
        this.pool = promise_1.default.createPool({
            host: config.host,
            port: config.port,
            user: config.user,
            password: config.password,
            database: config.database,
            connectionLimit: config.connectionLimit,
            charset: 'utf8mb4',
            ...(0, mysql_tls_options_1.getMysqlTlsOptions)(process.env, config.host)
        });
        void this.ensureImageUrlColumn();
        void this.ensureFileUrlColumn();
        void this.ensureSeenTimeColumn();
        void this.ensureLifecycleTimestampColumns();
        void this.ensureGroupSenderNameColumn();
        void this.ensureDedupIndex();
        void this.ensureLogsSequenceColumn();
        void this.ensureSecretariesTable();
        void this.ensureBotSessionsTable();
    }
    async ensureImageUrlColumn() {
        if (this.imageUrlColumnReady)
            return;
        try {
            await this.pool.execute(`ALTER TABLE \`${this.tableName}\` ADD COLUMN \`ImageUrl\` TEXT NULL`);
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            // ER_DUP_FIELDNAME = column already exists — expected on subsequent restarts.
            if (code !== 'ER_DUP_FIELDNAME' && !message.includes('Duplicate column')) {
                console.warn('[MYSQL] ensureImageUrlColumn warning:', message);
            }
        }
        this.imageUrlColumnReady = true;
    }
    async ensureFileUrlColumn() {
        if (this.fileUrlColumnReady)
            return;
        try {
            await this.pool.execute(`ALTER TABLE \`${this.tableName}\` ADD COLUMN \`FileUrl\` TEXT NULL`);
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            if (code !== 'ER_DUP_FIELDNAME' && !message.includes('Duplicate column')) {
                console.warn('[MYSQL] ensureFileUrlColumn warning:', message);
            }
        }
        this.fileUrlColumnReady = true;
    }
    async ensureSeenTimeColumn() {
        if (this.seenTimeColumnReady)
            return;
        try {
            await this.pool.execute(`ALTER TABLE \`${this.tableName}\` ADD COLUMN \`SeenTime\` DATETIME NULL DEFAULT NULL`);
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            if (code !== 'ER_DUP_FIELDNAME' && !message.includes('Duplicate column')) {
                console.warn('[MYSQL] ensureSeenTimeColumn warning:', message);
            }
        }
        this.seenTimeColumnReady = true;
    }
    /**
     * Ensures the message lifecycle timestamp columns exist:
     *   • `sentDateTime`    — sender's dispatch time (client-provided, DATETIME(3))
     *   • `receiveDateTime` — server ingest time (DATETIME(3))
     *   • `readDateTime`    — recipient read time (DATETIME(3))
     * Also backfills `sentDateTime` from the legacy `DateTime` column and
     * creates an index optimized for chronological chat retrieval.
     */
    async ensureLifecycleTimestampColumns() {
        if (this.lifecycleTimestampColumnsReady)
            return;
        const columnStatements = [
            `ALTER TABLE \`${this.tableName}\` ADD COLUMN \`sentDateTime\` DATETIME(3) NULL DEFAULT NULL`,
            `ALTER TABLE \`${this.tableName}\` ADD COLUMN \`receiveDateTime\` DATETIME(3) NULL DEFAULT NULL`,
            `ALTER TABLE \`${this.tableName}\` ADD COLUMN \`readDateTime\` DATETIME(3) NULL DEFAULT NULL`
        ];
        for (const statement of columnStatements) {
            try {
                await this.pool.execute(statement);
            }
            catch (err) {
                const code = err.code;
                const message = String(err.message || '');
                // ER_DUP_FIELDNAME = column already exists — expected on subsequent restarts.
                if (code !== 'ER_DUP_FIELDNAME' && !message.includes('Duplicate column')) {
                    console.warn('[MYSQL] ensureLifecycleTimestampColumns warning:', message);
                }
            }
        }
        try {
            // Backfill legacy rows so ordering by sentDateTime never drops history.
            await this.pool.execute(`UPDATE \`${this.tableName}\` SET \`sentDateTime\` = \`DateTime\` WHERE \`sentDateTime\` IS NULL`);
        }
        catch (err) {
            console.warn('[MYSQL] sentDateTime backfill warning:', String(err.message || ''));
        }
        try {
            // Index for optimized chronological message retrieval per chat partner.
            await this.pool.execute(`CREATE INDEX \`idx_chat_sentDateTime\` ON \`${this.tableName}\` (\`From\`, \`sentDateTime\`)`);
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            // ER_DUP_KEYNAME = index already exists — expected on subsequent restarts.
            if (code !== 'ER_DUP_KEYNAME' && !message.includes('Duplicate key name')) {
                console.warn('[MYSQL] idx_chat_sentDateTime warning:', message);
            }
        }
        try {
            // Index for receipt-status lookups (delivery/read receipt updates and
            // per-chat unread/receipt aggregation).
            await this.pool.execute(`CREATE INDEX \`idx_messages_receipt_status\` ON \`${this.tableName}\` (\`ToUser\`, \`From\`, \`readDateTime\`, \`receiveDateTime\`)`);
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            if (code !== 'ER_DUP_KEYNAME' && !message.includes('Duplicate key name')) {
                console.warn('[MYSQL] idx_messages_receipt_status warning:', message);
            }
        }
        this.lifecycleTimestampColumnsReady = true;
    }
    /**
     * For group messages the `From` column holds the group ID, so the user-facing
     * sender label (shown in the FCM notification) used to be lost on the way to
     * the DB.  Persist it in a dedicated column so missed-message recovery via
     * /messages/logs can return the same label that the push notification
     * displayed, and the in-app group bubble can render the sender name.
     */
    async ensureGroupSenderNameColumn() {
        if (this.groupSenderNameColumnReady)
            return;
        try {
            await this.pool.execute(`ALTER TABLE \`${this.tableName}\` ADD COLUMN \`GroupSenderName\` VARCHAR(255) NULL DEFAULT NULL`);
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            // ER_DUP_FIELDNAME = column already exists — expected on subsequent restarts.
            if (code !== 'ER_DUP_FIELDNAME' && !message.includes('Duplicate column')) {
                console.warn('[MYSQL] ensureGroupSenderNameColumn warning:', message);
            }
        }
        this.groupSenderNameColumnReady = true;
    }
    async ensureDedupIndex() {
        if (this.dedupIndexReady)
            return;
        // Drop obsolete MsgID-based index from v1.57 if it exists.
        try {
            await this.pool.execute(`DROP INDEX \`idx_msgid_touser\` ON \`${this.tableName}\``);
        }
        catch (_dropErr) {
            // Index may not exist — ignore.
        }
        try {
            await this.pool.execute(`CREATE INDEX \`idx_dedup_composite\` ON \`${this.tableName}\` (\`From\`(50), \`ToUser\`(50), \`DateTime\`)`);
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            // ER_DUP_KEYNAME = index already exists — expected on subsequent restarts.
            if (code !== 'ER_DUP_KEYNAME' && !message.includes('Duplicate key name')) {
                console.warn('[MYSQL] ensureDedupIndex warning:', message);
            }
        }
        this.dedupIndexReady = true;
    }
    async ensureLogsSequenceColumn() {
        if (this.logsSequenceColumnReady)
            return;
        try {
            // Add pts column for persistent sequence numbering (used by sync endpoints)
            await this.pool.execute(`ALTER TABLE \`${this.tableName}\` ADD COLUMN \`pts\` BIGINT DEFAULT NULL`);
            console.log('[MYSQL] Logs pts column added.');
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            // ER_DUP_FIELDNAME = column already exists — expected on subsequent restarts.
            if (code !== 'ER_DUP_FIELDNAME' && !message.includes('Duplicate column')) {
                console.warn('[MYSQL] ensureLogsSequenceColumn warning:', message);
            }
        }
        try {
            // Create index for pts-based ordering (sync queries will use this)
            await this.pool.execute(`CREATE INDEX \`idx_logs_pts\` ON \`${this.tableName}\` (\`pts\`, \`From\`, \`ToUser\`)`);
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            // ER_DUP_KEYNAME = index already exists — expected on subsequent restarts.
            if (code !== 'ER_DUP_KEYNAME' && !message.includes('Duplicate key name')) {
                console.warn('[MYSQL] ensureLogsSequenceColumn index warning:', message);
            }
        }
        this.logsSequenceColumnReady = true;
    }
    buildCompositeKeyFromPayload(payload) {
        return [
            normalizeDateTimeKey(payload.dateTime),
            toTrimmedString(payload.recipient),
            toTrimmedString(payload.sender) || 'System'
        ].join('|');
    }
    buildCompositeKeyFromRow(row) {
        return [
            normalizeDateTimeKey(row.dateTime),
            toTrimmedString(row.toUser),
            toTrimmedString(row.fromUser) || 'System'
        ].join('|');
    }
    async insertLog(payload) {
        const sender = toTrimmedString(payload.sender) || 'System';
        const recipient = toTrimmedString(payload.recipient);
        const message = toTrimmedString(payload.message);
        const status = toTrimmedString(payload.status);
        const details = toTrimmedString(payload.details);
        const msgId = resolveLogMessageId(payload.msgId, details);
        const recipientAuthJson = toTrimmedString(payload.recipientAuthJson);
        const dateTime = normalizeDateTimeForStorage(payload.dateTime);
        const imageUrl = toTrimmedString(payload.imageUrl);
        const fileUrl = toTrimmedString(payload.fileUrl);
        const groupSenderName = toTrimmedString(payload.groupSenderName);
        const sentDateTime = normalizeLifecycleDateTimeForStorage(payload.sentDateTime ?? payload.dateTime, dateTime);
        const receiveDateTime = new Date();
        await this.pool.execute(this.insertQuery, [dateTime, recipient, sender, msgId, message, status, details, recipientAuthJson, imageUrl || null, fileUrl || null, groupSenderName || null, sentDateTime, receiveDateTime]);
        return true;
    }
    /**
     * Insert a log entry only if no row with the same [From, ToUser, DateTime]
     * already exists. Uniqueness = [From, To, DateTime].
     * Same content with a different DateTime is a NEW message.
     * Returns true if a new row was inserted, false if it was a duplicate.
     */
    async insertLogIfNotDuplicate(payload) {
        await this.ensureDedupIndex();
        const sender = toTrimmedString(payload.sender) || 'System';
        const recipient = toTrimmedString(payload.recipient);
        const message = toTrimmedString(payload.message);
        const status = toTrimmedString(payload.status);
        const details = toTrimmedString(payload.details);
        const msgId = resolveLogMessageId(payload.msgId, details);
        const recipientAuthJson = toTrimmedString(payload.recipientAuthJson);
        const dateTime = normalizeDateTimeForStorage(payload.dateTime);
        const imageUrl = toTrimmedString(payload.imageUrl);
        const fileUrl = toTrimmedString(payload.fileUrl);
        const groupSenderName = toTrimmedString(payload.groupSenderName);
        const sentDateTime = normalizeLifecycleDateTimeForStorage(payload.sentDateTime ?? payload.dateTime, dateTime);
        const receiveDateTime = new Date();
        if (!recipient) {
            // Cannot deduplicate without recipient — fall back to normal insert
            await this.pool.execute(this.insertQuery, [dateTime, recipient, sender, msgId, message, status, details, recipientAuthJson, imageUrl || null, fileUrl || null, groupSenderName || null, sentDateTime, receiveDateTime]);
            return true;
        }
        const sql = `INSERT INTO \`${this.tableName}\` (\`DateTime\`, \`ToUser\`, \`From\`, \`MsgID\`, \`Message Preview\`, \`SuccessOrFailed\`, \`ErrorMessageOrSuccessCount\`, \`RecipientAuthJSON\`, \`ImageUrl\`, \`FileUrl\`, \`GroupSenderName\`, \`sentDateTime\`, \`receiveDateTime\`)
       SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
       FROM DUAL
       WHERE NOT EXISTS (
         SELECT 1 FROM \`${this.tableName}\`
         WHERE \`From\` = ? AND \`ToUser\` = ? AND \`DateTime\` = ?
         LIMIT 1
       )`;
        const [result] = await this.pool.execute(sql, [
            dateTime, recipient, sender, msgId, message, status, details, recipientAuthJson, imageUrl || null, fileUrl || null, groupSenderName || null, sentDateTime, receiveDateTime,
            sender, recipient, dateTime
        ]);
        const affectedRows = result.affectedRows ?? 0;
        return affectedRows > 0;
    }
    /**
     * Check if a log entry with the same [From, ToUser, DateTime] already exists.
     * Uniqueness = [From, To, DateTime] — content is NOT part of the key.
     */
    async hasDuplicateLog(sender, recipient, dateTime) {
        await this.ensureDedupIndex();
        const normalizedSender = toTrimmedString(sender) || 'System';
        const normalizedRecipient = toTrimmedString(recipient);
        const normalizedDateTime = normalizeDateTimeForStorage(dateTime);
        if (!normalizedRecipient)
            return false;
        const sql = `SELECT 1 FROM \`${this.tableName}\`
       WHERE \`From\` = ? AND \`ToUser\` = ? AND \`DateTime\` = ?
       LIMIT 1`;
        const [rows] = await this.pool.query(sql, [normalizedSender, normalizedRecipient, normalizedDateTime]);
        return Array.isArray(rows) && rows.length > 0;
    }
    async filterNewLogsByCompositeKey(payloads) {
        const normalizedPayloads = Array.isArray(payloads) ? payloads.filter(Boolean) : [];
        if (!normalizedPayloads.length) {
            return [];
        }
        const uniqueIncoming = new Map();
        normalizedPayloads.forEach((payload) => {
            const key = this.buildCompositeKeyFromPayload(payload);
            if (!uniqueIncoming.has(key)) {
                uniqueIncoming.set(key, payload);
            }
        });
        const dedupedIncoming = Array.from(uniqueIncoming.values());
        if (!dedupedIncoming.length) {
            return [];
        }
        const existingKeys = new Set();
        const chunkSize = 200;
        for (let start = 0; start < dedupedIncoming.length; start += chunkSize) {
            const chunk = dedupedIncoming.slice(start, start + chunkSize);
            if (!chunk.length)
                continue;
            const orClauses = [];
            const params = [];
            chunk.forEach((payload) => {
                orClauses.push('(`DateTime` = ? AND `ToUser` = ? AND `From` = ?)');
                params.push(normalizeDateTimeForStorage(payload.dateTime), toTrimmedString(payload.recipient), toTrimmedString(payload.sender) || 'System');
            });
            const [rows] = await this.pool.query(`SELECT \`DateTime\` AS dateTime, \`ToUser\` AS toUser, \`From\` AS fromUser, \`Message Preview\` AS messagePreview
         FROM \`${this.tableName}\`
         WHERE ${orClauses.join(' OR ')}`, params);
            rows.forEach((row) => {
                existingKeys.add(this.buildCompositeKeyFromRow(row));
            });
        }
        return dedupedIncoming.filter((payload) => !existingKeys.has(this.buildCompositeKeyFromPayload(payload)));
    }
    async insertLogsBulk(payloads, options = {}) {
        const normalizedPayloads = Array.isArray(payloads) ? payloads.filter(Boolean) : [];
        if (!normalizedPayloads.length) {
            return 0;
        }
        const rowsToInsert = options.dedupeExisting
            ? await this.filterNewLogsByCompositeKey(normalizedPayloads)
            : normalizedPayloads;
        if (!rowsToInsert.length) {
            return 0;
        }
        const connection = await this.pool.getConnection();
        try {
            await connection.beginTransaction();
            for (const payload of rowsToInsert) {
                const sender = toTrimmedString(payload.sender) || 'System';
                const recipient = toTrimmedString(payload.recipient);
                const message = toTrimmedString(payload.message);
                const status = toTrimmedString(payload.status);
                const details = toTrimmedString(payload.details);
                const msgId = resolveLogMessageId(payload.msgId, details);
                const recipientAuthJson = toTrimmedString(payload.recipientAuthJson);
                const dateTime = normalizeDateTimeForStorage(payload.dateTime);
                const imageUrl = toTrimmedString(payload.imageUrl);
                const fileUrl = toTrimmedString(payload.fileUrl);
                const groupSenderName = toTrimmedString(payload.groupSenderName);
                const sentDateTime = normalizeLifecycleDateTimeForStorage(payload.sentDateTime ?? payload.dateTime, dateTime);
                const receiveDateTime = new Date();
                await connection.execute(this.insertQuery, [
                    dateTime,
                    recipient,
                    sender,
                    msgId,
                    message,
                    status,
                    details,
                    recipientAuthJson,
                    imageUrl || null,
                    fileUrl || null,
                    groupSenderName || null,
                    sentDateTime,
                    receiveDateTime
                ]);
            }
            await connection.commit();
            return rowsToInsert.length;
        }
        catch (error) {
            await connection.rollback();
            throw error;
        }
        finally {
            connection.release();
        }
    }
    async truncateLogs() {
        await this.pool.query(`TRUNCATE TABLE \`${this.tableName}\``);
    }
    async getLogsMessagesForUser(user, options = {}) {
        const requestedUser = normalizePhone(user);
        if (!requestedUser) {
            return [];
        }
        // Redirect sync operations to MessageActivities instead of querying generic Logs table
        const allowedGroupIds = [
            ...(Array.isArray(options.allowedGroupIds) ? options.allowedGroupIds : []),
            ...(Array.isArray(options.dynamicGroupIds) ? options.dynamicGroupIds : []),
            ...(Array.isArray(options.hardcodedGroupIds) ? options.hardcodedGroupIds : []),
        ];
        return this.getMessageActivitiesForUser(requestedUser, {
            since: options.since,
            limit: options.limit,
            offset: options.offset,
            includeActions: true,
            includeMessages: true,
            allowedGroupIds
        });
    }
    /**
     * Raw audit log query for the generic Logs table.
     * Logs is strictly used for audit logging and debugging; message synchronization
     * is redirected to MessageActivities.
     */
    async getRawLogsAuditMessagesForUser(user, options = {}) {
        const requestedUser = normalizePhone(user);
        if (!requestedUser) {
            return [];
        }
        const limit = Math.max(1, Math.min(toPositiveInteger(options.limit, 700), 200000));
        const offset = Math.max(0, toPositiveInteger(options.offset, 0));
        const excludeSystem = options.excludeSystem !== false;
        // OPTIMIZATION: Parse the 'since' timestamp into a Date object for MySQL.
        // The DateTime column is stored with second-level precision (MySQL DATETIME),
        // so a since value with sub-second precision (e.g. 1746272873151) can
        // incorrectly exclude rows that were written in the same second
        // (e.g. DateTime = 1746272873000):
        //   '2026-05-03 10:47:53' > '2026-05-03 10:47:53.151'  →  FALSE (row excluded!)
        // Floor since to the nearest second, then subtract 1 ms so the comparison
        // becomes '2026-05-03 10:47:53' > '2026-05-03 10:47:52.999' → TRUE.
        // This trades a small chance of returning 1-2 already-seen duplicates
        // (handled by client-side dedup on messageId) for never missing a new row.
        const sinceTimestamp = Number(options.since) || 0;
        const sinceDate = sinceTimestamp > 0
            ? new Date(Math.floor(sinceTimestamp / 1000) * 1000 - 1)
            : null;
        const hardcodedGroupKeySet = new Set(Array.isArray(options.hardcodedGroupIds)
            ? options.hardcodedGroupIds.map((value) => normalizeGroupKey(value)).filter(Boolean)
            : []);
        // Build a map of restricted hardcoded groups to their normalized member lists.
        // Groups without explicit members are considered open to all users.
        const hardcodedGroupMembersMap = new Map();
        if (options.hardcodedGroupMembers && typeof options.hardcodedGroupMembers === 'object') {
            for (const [groupId, members] of Object.entries(options.hardcodedGroupMembers)) {
                const key = normalizeGroupKey(groupId);
                if (!key || !Array.isArray(members) || !members.length)
                    continue;
                hardcodedGroupMembersMap.set(key, new Set(members.map((m) => normalizePhone(m) || toTrimmedString(m).toLowerCase()).filter(Boolean)));
            }
        }
        // Dynamic (non-hardcoded) groups the requesting user belongs to.
        // Messages whose sender or toUser matches a dynamic group ID are allowed through.
        const dynamicGroupKeySet = new Set(Array.isArray(options.dynamicGroupIds)
            ? options.dynamicGroupIds.map((value) => normalizeGroupKey(value)).filter(Boolean)
            : []);
        const requiredMatches = offset + limit;
        const maxRawRowsToScan = Math.max(50000, Math.min(requiredMatches * 220, 5000000));
        let rawOffset = 0;
        let scannedRawRows = 0;
        let matchedCount = 0;
        const messages = [];
        while (messages.length < limit && scannedRawRows < maxRawRowsToScan && matchedCount < requiredMatches) {
            const remainingToCollect = Math.max(1, limit - messages.length);
            const remainingMatchesToScan = Math.max(1, requiredMatches - matchedCount);
            const remainingRawScan = Math.max(1, maxRawRowsToScan - scannedRawRows);
            const currentChunkSize = Math.max(3000, Math.min(25000, Math.min(remainingRawScan, Math.max(remainingToCollect * 12, remainingMatchesToScan * 6))));
            // MODIFIED QUERY: Inject the DateTime > ? filter to skip old messages at the DB level
            let sql = `SELECT 
          \`DateTime\` AS dateTime, 
          \`ToUser\` AS toUser, 
          \`From\` AS fromUser, 
          \`MsgID\` AS msgId, 
          \`Message Preview\` AS messagePreview, 
          \`SuccessOrFailed\` AS successOrFailed, 
          \`ErrorMessageOrSuccessCount\` AS errorMessageOrSuccessCount, 
          \`RecipientAuthJSON\` AS recipientAuthJson,
          \`UserReceivedTime\` AS userReceivedTime,
          \`ImageUrl\` AS imageUrl,
          \`FileUrl\` AS fileUrl,
          \`SeenTime\` AS seenTime,
          \`sentDateTime\` AS sentDateTime,
          \`receiveDateTime\` AS receiveDateTime,
          \`readDateTime\` AS readDateTime,
          \`GroupSenderName\` AS groupSenderName 
        FROM \`${this.tableName}\` 
        WHERE 1=1`;
            const params = [];
            if (sinceDate) {
                sql += ` AND \`DateTime\` > ?`;
                params.push(sinceDate);
            }
            sql += ` ORDER BY \`DateTime\` DESC LIMIT ?, ?`;
            params.push(rawOffset, currentChunkSize);
            const [rows] = await this.pool.query(sql, params);
            if (!rows.length) {
                break;
            }
            for (let rowIndex = 0; rowIndex < rows.length && messages.length < limit; rowIndex += 1) {
                const row = rows[rowIndex];
                // --- Preservation of your existing Sender/Recipient logic ---
                const senderRaw = toTrimmedString(row.fromUser);
                const senderLower = senderRaw.toLowerCase();
                const sender = normalizePhone(senderRaw) || senderRaw;
                const senderPhone = normalizePhone(sender);
                const isOutgoingFromRequestedUser = Boolean(senderPhone && senderPhone === requestedUser);
                const isHardcodedGlobalGroupSender = hardcodedGroupKeySet.has(normalizeGroupKey(senderRaw));
                // Dynamic group: sender or toUser is a "group:xxx" identifier
                const isDynamicGroupSender = senderLower.startsWith('group:');
                const rawToUser = toTrimmedString(row.toUser);
                const recipients = new Set([
                    ...parseRecipientUsernames(rawToUser),
                    ...parseRecipientsFromAuthJson(row.recipientAuthJson)
                ]);
                const toUserNormalizedPhone = normalizePhone(rawToUser);
                const resolvedToUser = toUserNormalizedPhone || rawToUser;
                const toUserLower = rawToUser.toLowerCase();
                const isDynamicGroupToUser = toUserLower.startsWith('group:');
                const isGroupTargetRow = Boolean(rawToUser &&
                    !toUserNormalizedPhone &&
                    toUserLower !== 'system' &&
                    toUserLower !== 'all' &&
                    rawToUser !== '*');
                // Security/Filtering Check
                if (!recipients.has(requestedUser) && !isOutgoingFromRequestedUser) {
                    if (isHardcodedGlobalGroupSender) {
                        // Sender is a hardcoded group (e.g. 'דוברות').
                        // Groups with an explicit members list are restricted; others are open to all.
                        const senderGroupKey = normalizeGroupKey(senderRaw);
                        const restrictedMembers = hardcodedGroupMembersMap.get(senderGroupKey);
                        if (restrictedMembers && !restrictedMembers.has(requestedUser)) {
                            continue;
                        }
                    }
                    else if (isDynamicGroupSender && dynamicGroupKeySet.has(senderLower)) {
                        // Sender is a dynamic group (e.g. "group:grp_xxx") the user belongs to — allow.
                    }
                    else if (isDynamicGroupToUser && dynamicGroupKeySet.has(toUserLower)) {
                        // ToUser is a dynamic group the user belongs to — allow.
                    }
                    else if (isGroupTargetRow) {
                        // ToUser is a group name (non-phone).
                        const toGroupKey = normalizeGroupKey(rawToUser);
                        const restrictedMembers = hardcodedGroupMembersMap.get(toGroupKey);
                        if (restrictedMembers) {
                            // Hardcoded group with explicit members – check membership.
                            if (!restrictedMembers.has(requestedUser)) {
                                continue;
                            }
                        }
                        else if (hardcodedGroupKeySet.has(toGroupKey)) {
                            // Hardcoded group without explicit members (e.g. 'דוברות') – open to all.
                        }
                        else {
                            // Non-hardcoded group – user is not a listed recipient, skip.
                            continue;
                        }
                    }
                    else {
                        continue;
                    }
                }
                if (!sender)
                    continue;
                if (excludeSystem && sender.toLowerCase() === 'system') {
                    continue;
                }
                // Status Filtering
                const status = toTrimmedString(row.successOrFailed).toLowerCase();
                if (status.startsWith('fail') || status.startsWith('error')) {
                    continue;
                }
                // Action and Metadata Parsing
                const details = toTrimmedString(row.errorMessageOrSuccessCount);
                const detailsMap = parseLogDetailsMap(details);
                const actionTypeFromDetails = toTrimmedString(detailsMap.type || detailsMap.actionType || detailsMap.action_type).toLowerCase();
                const isDeletedStatus = status.startsWith('deleted');
                const resolvedActionType = isDeletedStatus ? 'delete-action' : actionTypeFromDetails;
                const body = toTrimmedString(row.messagePreview);
                const imageUrl = toTrimmedString(row.imageUrl);
                const fileUrl = toTrimmedString(row.fileUrl);
                const resolvedBody = resolvedActionType
                    ? body
                    : resolveLogMessageBody(body, detailsMap, imageUrl, fileUrl);
                if (!resolvedActionType) {
                    if (!resolvedBody && !imageUrl && !fileUrl)
                        continue;
                }
                const timestamp = parseFlexibleTimestamp(row.dateTime) || Date.now();
                const sentDateTime = parseFlexibleTimestamp(row.sentDateTime) || timestamp;
                const receiveDateTime = parseFlexibleTimestamp(row.receiveDateTime) || undefined;
                const readDateTime = parseFlexibleTimestamp(row.readDateTime) || undefined;
                const msgIdFromRowOrDetails = toTrimmedString(row.msgId ||
                    detailsMap.messageId ||
                    detailsMap.message_id ||
                    detailsMap.targetMessageId);
                const messageId = msgIdFromRowOrDetails || `db-logs-${timestamp}-${rawOffset + rowIndex}`;
                const deletedAt = parseFlexibleTimestamp(detailsMap.deletedAt || detailsMap.deleted_at || timestamp) || timestamp;
                if (resolvedActionType === 'delete-action' && !msgIdFromRowOrDetails) {
                    continue;
                }
                // Pagination Logic
                const nextMatchedCount = matchedCount + 1;
                if (nextMatchedCount <= offset) {
                    matchedCount = nextMatchedCount;
                    continue;
                }
                // Data Mapping
                messages.push({
                    id: `db-logs-${timestamp}-${rawOffset + rowIndex}`,
                    messageId,
                    sender,
                    toUser: resolvedToUser || undefined,
                    body: resolvedBody || body,
                    imageUrl: imageUrl || undefined,
                    fileUrl: fileUrl || undefined,
                    timestamp,
                    sentDateTime,
                    receiveDateTime,
                    readDateTime,
                    recipient: requestedUser,
                    status,
                    details,
                    type: resolvedActionType || undefined,
                    deletedAt: resolvedActionType === 'delete-action' ? deletedAt : undefined,
                    groupId: toTrimmedString(detailsMap.groupId || detailsMap.group_id)
                        || (isDynamicGroupSender ? senderRaw : undefined)
                        || (isDynamicGroupToUser ? rawToUser : undefined),
                    messageIds: toTrimmedString(detailsMap.messageIds || detailsMap.message_ids) || undefined,
                    targetMessageId: toTrimmedString(detailsMap.targetMessageId || detailsMap.target_message_id || detailsMap.messageId || detailsMap.message_id) || undefined,
                    emoji: toTrimmedString(detailsMap.emoji || detailsMap.reaction) || undefined,
                    reactor: toTrimmedString(detailsMap.reactor || detailsMap.user) || undefined,
                    // Persisted human display name for group senders. message.controller.js
                    // uses this when present; otherwise it falls back to a MessageActivities
                    // lookup by MessageId for older rows that pre-date this column.
                    groupSenderName: toTrimmedString(row.groupSenderName) || undefined,
                    userReceivedTime: parseFlexibleTimestamp(row.userReceivedTime) || undefined
                });
                matchedCount = nextMatchedCount;
            }
            rawOffset += rows.length;
            scannedRawRows += rows.length;
            if (rows.length < currentChunkSize) {
                break;
            }
        }
        // Strict chronological order: sentDateTime ASC (fallback to DateTime),
        // stable id tiebreak so equal timestamps keep their insertion order.
        messages.reverse();
        messages.sort((a, b) => {
            const aTime = Number(a.sentDateTime ?? a.timestamp) || 0;
            const bTime = Number(b.sentDateTime ?? b.timestamp) || 0;
            if (aTime !== bTime)
                return aTime - bTime;
            return String(a.id || '').localeCompare(String(b.id || ''));
        });
        return messages;
    }
    async updateUserReceivedTime(msgId, receivedAt) {
        const safeMsgId = toTrimmedString(msgId);
        if (!safeMsgId)
            return false;
        // Only update if not yet acknowledged: NULL means never set, DateTime equality means
        // the column still holds the default send-time and the real receive time is unknown.
        const sql = `UPDATE \`${this.tableName}\` SET \`UserReceivedTime\` = ? WHERE \`MsgID\` = ? AND (\`UserReceivedTime\` IS NULL OR \`UserReceivedTime\` = \`DateTime\`)`;
        const [result] = await this.pool.execute(sql, [receivedAt, safeMsgId]);
        return Boolean(result && result.affectedRows > 0);
    }
    async updateUserReceivedTimeBatch(entries) {
        if (!Array.isArray(entries) || entries.length === 0)
            return 0;
        const validEntries = entries
            .map((e) => ({ msgId: toTrimmedString(e.msgId), receivedAt: e.receivedAt }))
            .filter((e) => e.msgId);
        if (!validEntries.length)
            return 0;
        let totalAffected = 0;
        const chunkSize = 100;
        for (let i = 0; i < validEntries.length; i += chunkSize) {
            const chunk = validEntries.slice(i, i + chunkSize);
            const cases = [];
            const whenParams = [];
            const inParams = [];
            for (const entry of chunk) {
                cases.push('WHEN ? THEN ?');
                whenParams.push(entry.msgId, entry.receivedAt);
                inParams.push(entry.msgId);
            }
            const placeholders = chunk.map(() => '?').join(', ');
            // Same idempotent guard as single update — skip rows already acknowledged.
            const sql = `UPDATE \`${this.tableName}\` SET \`UserReceivedTime\` = CASE \`MsgID\` ${cases.join(' ')} END WHERE \`MsgID\` IN (${placeholders}) AND (\`UserReceivedTime\` IS NULL OR \`UserReceivedTime\` = \`DateTime\`)`;
            const params = [...whenParams, ...inParams];
            const [result] = await this.pool.execute(sql, params);
            totalAffected += result.affectedRows || 0;
        }
        return totalAffected;
    }
    /**
     * Mark messages as seen for a specific user.
     * Sets SeenTime = NOW() for messages directed to the user in the given chat
     * that have not yet been seen (SeenTime IS NULL).
     */
    async markMessagesSeen(user, chatId) {
        await this.ensureSeenTimeColumn();
        await this.ensureLifecycleTimestampColumns();
        const safeUser = toTrimmedString(user).toLowerCase();
        const safeChatId = toTrimmedString(chatId);
        if (!safeUser || !safeChatId)
            return 0;
        try {
            // For group/community messages the ToUser column holds the groupId,
            // and `From` is the sender. For direct messages ToUser is the recipient.
            // A message is "for this user in this chat" when:
            //   (ToUser = chatId AND From != user)  — group msgs received
            //   (ToUser = user AND From = chatId)   — DMs received from chatId
            const sql = `UPDATE \`${this.tableName}\`
        SET \`SeenTime\` = NOW(), \`readDateTime\` = COALESCE(\`readDateTime\`, NOW(3))
        WHERE \`SeenTime\` IS NULL
          AND (
            (LOWER(\`ToUser\`) = ? AND LOWER(\`From\`) != ?)
            OR
            (LOWER(\`ToUser\`) = ? AND LOWER(\`From\`) = ?)
          )`;
            const [result] = await this.pool.execute(sql, [
                safeChatId, safeUser,
                safeUser, safeChatId
            ]);
            return result.affectedRows || 0;
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] markMessagesSeen error:', message);
            return 0;
        }
    }
    /**
     * Mark messages as delivered to a recipient's device.
     * Sets `receiveDateTime` (delivery acknowledgment time) for messages sent to
     * the recipient in the given chat that do not have one yet. Uses COALESCE so
     * the earliest recorded delivery time is never overwritten.
     */
    async markMessagesDelivered(recipient, chatId) {
        await this.ensureLifecycleTimestampColumns();
        const safeRecipient = toTrimmedString(recipient).toLowerCase();
        const safeChatId = toTrimmedString(chatId).toLowerCase();
        if (!safeRecipient || !safeChatId)
            return 0;
        try {
            // Mirrors markMessagesSeen chat semantics:
            //   (ToUser = chatId AND From != recipient) — group msgs received
            //   (ToUser = recipient AND From = chatId)  — DMs received from chatId
            const sql = `UPDATE \`${this.tableName}\`
        SET \`receiveDateTime\` = COALESCE(\`receiveDateTime\`, NOW(3))
        WHERE \`receiveDateTime\` IS NULL
          AND (
            (LOWER(\`ToUser\`) = ? AND LOWER(\`From\`) != ?)
            OR
            (LOWER(\`ToUser\`) = ? AND LOWER(\`From\`) = ?)
          )`;
            const [result] = await this.pool.execute(sql, [
                safeChatId, safeRecipient,
                safeRecipient, safeChatId
            ]);
            return result.affectedRows || 0;
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] markMessagesDelivered error:', message);
            return 0;
        }
    }
    /**
     * Backfill SeenTime for all existing rows that have SeenTime IS NULL.
     * Sets SeenTime = DateTime (the send time) so they count as "already seen".
     * This should be called once during migration.
     */
    async backfillSeenTimeWithSendTime() {
        await this.ensureSeenTimeColumn();
        try {
            const [result] = await this.pool.execute(`UPDATE \`${this.tableName}\` SET \`SeenTime\` = \`DateTime\` WHERE \`SeenTime\` IS NULL`);
            const affected = result.affectedRows || 0;
            if (affected > 0) {
                console.log(`[MYSQL] Backfilled SeenTime for ${affected} existing log row(s).`);
            }
            return affected;
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] backfillSeenTimeWithSendTime error:', message);
            return 0;
        }
    }
    /**
     * Get unseen message counts per chat for a given user.
     * Returns a map of chatId → count of messages where SeenTime IS NULL.
     */
    async getUnseenCountsByUser(user) {
        await this.ensureSeenTimeColumn();
        const safeUser = toTrimmedString(user).toLowerCase();
        if (!safeUser)
            return {};
        try {
            // Group messages: ToUser = groupId, From != user
            // DM messages: ToUser = user, From = sender
            const sql = `SELECT
          CASE
            WHEN LOWER(\`ToUser\`) = ? THEN LOWER(\`From\`)
            ELSE LOWER(\`ToUser\`)
          END AS chatId,
          COUNT(*) AS cnt
        FROM \`${this.tableName}\`
        WHERE \`SeenTime\` IS NULL
          AND (
            LOWER(\`ToUser\`) = ?
            OR (LOWER(\`ToUser\`) != ? AND LOWER(\`From\`) != ?)
          )
        GROUP BY chatId`;
            const [rows] = await this.pool.query(sql, [
                safeUser, safeUser, safeUser, safeUser
            ]);
            const result = {};
            for (const row of rows) {
                const chatId = toTrimmedString(row.chatId);
                const cnt = Number(row.cnt) || 0;
                if (chatId && cnt > 0) {
                    result[chatId] = cnt;
                }
            }
            return result;
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] getUnseenCountsByUser error:', message);
            return {};
        }
    }
    // ─── Flutter push registration debug table ──────────────────────────────────
    async ensureFlutterPushRegistrationDebugTable() {
        if (this.flutterPushRegistrationDebugTableReady)
            return;
        try {
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`FlutterPushRegistrationDebug\` (
          \`Id\` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
          \`CreatedAt\` DATETIME DEFAULT CURRENT_TIMESTAMP,
          \`Action\` VARCHAR(64) NOT NULL,
          \`Username\` VARCHAR(100) DEFAULT NULL,
          \`Platform\` VARCHAR(50) DEFAULT NULL,
          \`TokenHash\` CHAR(64) DEFAULT NULL,
          \`TokenPreview\` VARCHAR(40) DEFAULT NULL,
          \`TokenLength\` INT UNSIGNED DEFAULT NULL,
          \`Status\` VARCHAR(32) NOT NULL,
          \`Message\` VARCHAR(512) DEFAULT NULL,
          \`SheetColumn\` VARCHAR(8) DEFAULT NULL,
          \`TokenCountForUser\` INT UNSIGNED DEFAULT NULL,
          \`Removed\` TINYINT(1) DEFAULT NULL,
          \`RequestIp\` VARCHAR(128) DEFAULT NULL,
          \`UserAgent\` TEXT DEFAULT NULL,
          \`RoutePath\` VARCHAR(255) DEFAULT NULL,
          PRIMARY KEY (\`Id\`),
          INDEX \`idx_fprd_created_at\` (\`CreatedAt\`),
          INDEX \`idx_fprd_username\` (\`Username\`),
          INDEX \`idx_fprd_platform\` (\`Platform\`),
          INDEX \`idx_fprd_token_hash\` (\`TokenHash\`),
          INDEX \`idx_fprd_status\` (\`Status\`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            this.flutterPushRegistrationDebugTableReady = true;
            console.log('[MYSQL] FlutterPushRegistrationDebug table ensured.');
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureFlutterPushRegistrationDebugTable warning:', message);
        }
    }
    async ensureFlutterPushRegistrationDebugActionColumnWidth() {
        if (this.flutterPushRegistrationDebugActionColumnWidthReady)
            return;
        try {
            // Widen Action from VARCHAR(32) to VARCHAR(64) for existing tables.
            // Action strings like ios_remote_notifications_register_requested (44 chars)
            // were being silently truncated or dropped in strict MySQL mode.
            // This ALTER is idempotent — running it on a fresh table (already VARCHAR(64))
            // is a no-op that completes in milliseconds.
            await this.pool.execute(`ALTER TABLE \`FlutterPushRegistrationDebug\` MODIFY COLUMN \`Action\` VARCHAR(64) NOT NULL`);
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureFlutterPushRegistrationDebugActionColumnWidth warning:', message, '— Action strings longer than 32 chars may be silently truncated by MySQL.');
        }
        this.flutterPushRegistrationDebugActionColumnWidthReady = true;
    }
    async ensureFlutterPushRegistrationDebugFullResponseColumn() {
        if (this.flutterPushRegistrationDebugFullResponseColumnReady)
            return;
        try {
            const [columns] = await this.pool.query('SHOW COLUMNS FROM `FlutterPushRegistrationDebug`');
            const hasFullResponse = columns.some((column) => String(column.Field || '').toLowerCase() === 'fullresponse');
            if (!hasFullResponse) {
                await this.pool.execute('ALTER TABLE `FlutterPushRegistrationDebug` ADD COLUMN `FullResponse` TEXT DEFAULT NULL');
            }
        }
        catch (err) {
            const code = err.code;
            const message = String(err.message || '');
            // Another app instance may add the column after our SHOW COLUMNS query.
            if (code !== 'ER_DUP_FIELDNAME' && !message.toLowerCase().includes('duplicate column')) {
                console.warn('[MYSQL] ensureFlutterPushRegistrationDebugFullResponseColumn warning:', message);
            }
        }
        this.flutterPushRegistrationDebugFullResponseColumnReady = true;
    }
    async insertFlutterPushRegistrationDebugEvent(event) {
        await this.ensureFlutterPushRegistrationDebugTable();
        await this.ensureFlutterPushRegistrationDebugActionColumnWidth();
        await this.ensureFlutterPushRegistrationDebugFullResponseColumn();
        try {
            const tokenLength = Number(event.tokenLength);
            const tokenCountForUser = Number(event.tokenCountForUser);
            await this.pool.execute(`INSERT INTO \`FlutterPushRegistrationDebug\`
           (\`Action\`, \`Username\`, \`Platform\`, \`TokenHash\`, \`TokenPreview\`, \`TokenLength\`, \`Status\`, \`Message\`, \`FullResponse\`, \`SheetColumn\`, \`TokenCountForUser\`, \`Removed\`, \`RequestIp\`, \`UserAgent\`, \`RoutePath\`)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, [
                toTrimmedString(event.action) || 'unknown',
                toTrimmedString(event.username) || null,
                toTrimmedString(event.platform) || null,
                toTrimmedString(event.tokenHash) || null,
                toTrimmedString(event.tokenPreview) || null,
                Number.isFinite(tokenLength) && tokenLength >= 0 ? Math.floor(tokenLength) : null,
                toTrimmedString(event.status) || 'unknown',
                toTrimmedString(event.message).slice(0, 512) || null,
                toTrimmedString(event.fullResponse) || null,
                toTrimmedString(event.sheetColumn) || null,
                Number.isFinite(tokenCountForUser) && tokenCountForUser >= 0 ? Math.floor(tokenCountForUser) : null,
                event.removed === null || event.removed === undefined ? null : (event.removed ? 1 : 0),
                toTrimmedString(event.requestIp) || null,
                toTrimmedString(event.userAgent) || null,
                toTrimmedString(event.routePath) || null
            ]);
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] insertFlutterPushRegistrationDebugEvent warning:', message);
        }
    }
    async ensureCommunityGroupsTables() {
        if (this.communityGroupsTablesReady)
            return;
        try {
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`CommunityGroups\` (
          \`GroupId\` VARCHAR(255) NOT NULL,
          \`GroupName\` VARCHAR(255) NOT NULL,
          \`IsEnabled\` TINYINT(1) NOT NULL DEFAULT 1,
          \`CreatedAt\` DATETIME DEFAULT CURRENT_TIMESTAMP,
          \`UpdatedAt\` DATETIME DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
          PRIMARY KEY (\`GroupId\`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            // Add IsEnabled column to existing tables that pre-date this migration
            await this.pool.execute(`
        ALTER TABLE \`CommunityGroups\`
          ADD COLUMN IF NOT EXISTS \`IsEnabled\` TINYINT(1) NOT NULL DEFAULT 1
      `).catch(() => undefined);
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`CommunityGroupMembers\` (
          \`GroupId\` VARCHAR(255) NOT NULL,
          \`Phone\` VARCHAR(50) NOT NULL,
          PRIMARY KEY (\`GroupId\`, \`Phone\`),
          FOREIGN KEY (\`GroupId\`) REFERENCES \`CommunityGroups\`(\`GroupId\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`CommunityGroupWriters\` (
          \`GroupId\` VARCHAR(255) NOT NULL,
          \`Phone\` VARCHAR(50) NOT NULL,
          PRIMARY KEY (\`GroupId\`, \`Phone\`),
          FOREIGN KEY (\`GroupId\`) REFERENCES \`CommunityGroups\`(\`GroupId\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            this.communityGroupsTablesReady = true;
            console.log('[MYSQL] Community groups tables ensured.');
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureCommunityGroupsTables warning:', message);
        }
    }
    async loadCommunityGroups() {
        const cached = this.communityGroupsCache;
        if (cached && cached.expiresAt > Date.now()) {
            return cached.data;
        }
        await this.ensureCommunityGroupsTables();
        try {
            // Run the group/member/writer lookups in parallel (instead of
            // sequentially) to cut round-trip latency during app launch.
            const [[groupRows], [memberRows], [writerRows]] = await Promise.all([
                this.pool.execute('SELECT `GroupId`, `GroupName`, `IsEnabled` FROM `CommunityGroups` WHERE `IsEnabled` = 1 ORDER BY `GroupId`'),
                this.pool.execute('SELECT `GroupId`, `Phone` FROM `CommunityGroupMembers` ORDER BY `GroupId`, `Phone`'),
                this.pool.execute('SELECT `GroupId`, `Phone` FROM `CommunityGroupWriters` ORDER BY `GroupId`, `Phone`')
            ]);
            if (!groupRows.length) {
                this.communityGroupsCache = { data: [], expiresAt: Date.now() + MysqlLogsService.GROUPS_CACHE_TTL_MS };
                return [];
            }
            const membersMap = new Map();
            for (const row of memberRows) {
                const gid = toTrimmedString(row.GroupId);
                const phone = toTrimmedString(row.Phone);
                if (!gid || !phone)
                    continue;
                if (!membersMap.has(gid))
                    membersMap.set(gid, []);
                membersMap.get(gid).push(phone);
            }
            const writersMap = new Map();
            for (const row of writerRows) {
                const gid = toTrimmedString(row.GroupId);
                const phone = toTrimmedString(row.Phone);
                if (!gid || !phone)
                    continue;
                if (!writersMap.has(gid))
                    writersMap.set(gid, []);
                writersMap.get(gid).push(phone);
            }
            return groupRows.map((row) => {
                const groupId = toTrimmedString(row.GroupId);
                return {
                    groupId,
                    groupName: toTrimmedString(row.GroupName),
                    members: membersMap.get(groupId) ?? [],
                    writers: writersMap.get(groupId) ?? [],
                    isEnabled: row.IsEnabled !== 0
                };
            }).filter((g) => g.groupId && g.groupName);
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] loadCommunityGroups error:', message);
            return [];
        }
    }
    async seedCommunityGroupIfEmpty(config) {
        await this.ensureCommunityGroupsTables();
        try {
            const [existing] = await this.pool.execute('SELECT `GroupId` FROM `CommunityGroups` WHERE `GroupId` = ?', [config.groupId]);
            if (existing.length > 0)
                return false;
            await this.pool.execute('INSERT INTO `CommunityGroups` (`GroupId`, `GroupName`) VALUES (?, ?)', [config.groupId, config.groupName]);
            for (const phone of config.members) {
                await this.pool.execute('INSERT IGNORE INTO `CommunityGroupMembers` (`GroupId`, `Phone`) VALUES (?, ?)', [config.groupId, phone]);
            }
            for (const phone of config.writers) {
                await this.pool.execute('INSERT IGNORE INTO `CommunityGroupWriters` (`GroupId`, `Phone`) VALUES (?, ?)', [config.groupId, phone]);
            }
            console.log(`[MYSQL] Seeded community group: ${config.groupId}`);
            return true;
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn(`[MYSQL] seedCommunityGroupIfEmpty(${config.groupId}) warning:`, message);
            return false;
        }
    }
    // ── Chat Groups (all groups) MySQL persistence ──
    async ensureChatGroupsTables() {
        if (this.chatGroupsTablesReady)
            return;
        try {
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`ChatGroups\` (
          \`GroupId\` VARCHAR(255) NOT NULL,
          \`GroupName\` VARCHAR(255) NOT NULL,
          \`CreatedBy\` VARCHAR(100) DEFAULT NULL,
          \`Type\` VARCHAR(50) DEFAULT 'group',
          \`CreatedAt\` BIGINT DEFAULT NULL,
          \`UpdatedAt\` BIGINT DEFAULT NULL,
          PRIMARY KEY (\`GroupId\`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`ChatGroupMembers\` (
          \`GroupId\` VARCHAR(255) NOT NULL,
          \`Phone\` VARCHAR(100) NOT NULL,
          PRIMARY KEY (\`GroupId\`, \`Phone\`),
          FOREIGN KEY (\`GroupId\`) REFERENCES \`ChatGroups\`(\`GroupId\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`ChatGroupAdmins\` (
          \`GroupId\` VARCHAR(255) NOT NULL,
          \`Phone\` VARCHAR(100) NOT NULL,
          PRIMARY KEY (\`GroupId\`, \`Phone\`),
          FOREIGN KEY (\`GroupId\`) REFERENCES \`ChatGroups\`(\`GroupId\`) ON DELETE CASCADE
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            this.chatGroupsTablesReady = true;
            console.log('[MYSQL] Chat groups tables ensured.');
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureChatGroupsTables warning:', message);
        }
    }
    async loadAllChatGroups() {
        await this.ensureChatGroupsTables();
        try {
            const [groupRows] = await this.pool.execute('SELECT `GroupId`, `GroupName`, `CreatedBy`, `Type`, `CreatedAt`, `UpdatedAt` FROM `ChatGroups` ORDER BY `GroupId`');
            if (!groupRows.length)
                return [];
            const [memberRows] = await this.pool.execute('SELECT `GroupId`, `Phone` FROM `ChatGroupMembers` ORDER BY `GroupId`, `Phone`');
            const [adminRows] = await this.pool.execute('SELECT `GroupId`, `Phone` FROM `ChatGroupAdmins` ORDER BY `GroupId`, `Phone`');
            const membersMap = new Map();
            for (const row of memberRows) {
                const gid = toTrimmedString(row.GroupId);
                const phone = toTrimmedString(row.Phone);
                if (!gid || !phone)
                    continue;
                if (!membersMap.has(gid))
                    membersMap.set(gid, []);
                membersMap.get(gid).push(phone);
            }
            const adminsMap = new Map();
            for (const row of adminRows) {
                const gid = toTrimmedString(row.GroupId);
                const phone = toTrimmedString(row.Phone);
                if (!gid || !phone)
                    continue;
                if (!adminsMap.has(gid))
                    adminsMap.set(gid, []);
                adminsMap.get(gid).push(phone);
            }
            return groupRows.map((row) => {
                const groupId = toTrimmedString(row.GroupId);
                return {
                    groupId,
                    groupName: toTrimmedString(row.GroupName),
                    members: membersMap.get(groupId) ?? [],
                    admins: adminsMap.get(groupId) ?? [],
                    createdBy: toTrimmedString(row.CreatedBy) || null,
                    type: toTrimmedString(row.Type) || 'group',
                    createdAt: Number(row.CreatedAt) || 0,
                    updatedAt: Number(row.UpdatedAt) || 0
                };
            }).filter((g) => g.groupId && g.groupName);
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] loadAllChatGroups error:', message);
            return [];
        }
    }
    async upsertChatGroup(group) {
        await this.ensureChatGroupsTables();
        const conn = await this.pool.getConnection();
        try {
            await conn.beginTransaction();
            // Preserve existing real group name when the incoming name equals the GroupId.
            // This prevents ID-like values (e.g. "group:grp_xyz") from overwriting real names.
            await conn.execute(`INSERT INTO \`ChatGroups\` (\`GroupId\`, \`GroupName\`, \`CreatedBy\`, \`Type\`, \`CreatedAt\`, \`UpdatedAt\`)
         VALUES (?, ?, ?, ?, ?, ?)
         ON DUPLICATE KEY UPDATE
           \`GroupName\` = IF(VALUES(\`GroupName\`) != \`GroupId\`, VALUES(\`GroupName\`), \`GroupName\`),
           \`CreatedBy\` = COALESCE(VALUES(\`CreatedBy\`), \`CreatedBy\`),
           \`Type\` = VALUES(\`Type\`),
           \`UpdatedAt\` = VALUES(\`UpdatedAt\`)`, [
                group.groupId,
                group.groupName,
                group.createdBy || null,
                group.type || 'group',
                group.createdAt || Date.now(),
                group.updatedAt || Date.now()
            ]);
            // Replace members
            await conn.execute('DELETE FROM `ChatGroupMembers` WHERE `GroupId` = ?', [group.groupId]);
            const validMembers = group.members.filter(Boolean);
            if (validMembers.length > 0) {
                const placeholders = validMembers.map(() => '(?, ?)').join(', ');
                const params = validMembers.flatMap((phone) => [group.groupId, phone]);
                await conn.execute(`INSERT IGNORE INTO \`ChatGroupMembers\` (\`GroupId\`, \`Phone\`) VALUES ${placeholders}`, params);
            }
            // Replace admins
            await conn.execute('DELETE FROM `ChatGroupAdmins` WHERE `GroupId` = ?', [group.groupId]);
            const validAdmins = group.admins.filter(Boolean);
            if (validAdmins.length > 0) {
                const placeholders = validAdmins.map(() => '(?, ?)').join(', ');
                const params = validAdmins.flatMap((phone) => [group.groupId, phone]);
                await conn.execute(`INSERT IGNORE INTO \`ChatGroupAdmins\` (\`GroupId\`, \`Phone\`) VALUES ${placeholders}`, params);
            }
            await conn.commit();
            return true;
        }
        catch (err) {
            await conn.rollback().catch(() => undefined);
            const message = String(err.message || '');
            console.warn(`[MYSQL] upsertChatGroup(${group.groupId}) warning:`, message);
            return false;
        }
        finally {
            conn.release();
        }
    }
    async seedChatGroupsFromRuntime(groups) {
        await this.ensureChatGroupsTables();
        let seeded = 0;
        try {
            const [existingRows] = await this.pool.execute('SELECT `GroupId` FROM `ChatGroups`');
            if (existingRows.length > 0) {
                // DB already has groups – skip seeding
                return 0;
            }
            for (const group of groups) {
                if (!group.groupId || !group.groupName)
                    continue;
                const ok = await this.upsertChatGroup(group);
                if (ok)
                    seeded++;
            }
            if (seeded > 0) {
                console.log(`[MYSQL] Seeded ${seeded} chat group(s) from runtime into DB.`);
            }
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] seedChatGroupsFromRuntime warning:', message);
        }
        return seeded;
    }
    // ─── Admin: Community Group CRUD ────────────────────────────────────────────
    /** List ALL community groups (enabled and disabled) — for admin UI. */
    async adminListCommunityGroups() {
        await this.ensureCommunityGroupsTables();
        try {
            const [groupRows] = await this.pool.execute('SELECT `GroupId`, `GroupName`, `IsEnabled` FROM `CommunityGroups` ORDER BY `GroupId`');
            if (!groupRows.length)
                return [];
            const [memberRows] = await this.pool.execute('SELECT `GroupId`, `Phone` FROM `CommunityGroupMembers` ORDER BY `GroupId`, `Phone`');
            const [writerRows] = await this.pool.execute('SELECT `GroupId`, `Phone` FROM `CommunityGroupWriters` ORDER BY `GroupId`, `Phone`');
            const membersMap = new Map();
            for (const row of memberRows) {
                const gid = toTrimmedString(row.GroupId);
                const phone = toTrimmedString(row.Phone);
                if (!gid || !phone)
                    continue;
                if (!membersMap.has(gid))
                    membersMap.set(gid, []);
                membersMap.get(gid).push(phone);
            }
            const writersMap = new Map();
            for (const row of writerRows) {
                const gid = toTrimmedString(row.GroupId);
                const phone = toTrimmedString(row.Phone);
                if (!gid || !phone)
                    continue;
                if (!writersMap.has(gid))
                    writersMap.set(gid, []);
                writersMap.get(gid).push(phone);
            }
            return groupRows.map((row) => {
                const groupId = toTrimmedString(row.GroupId);
                return {
                    groupId,
                    groupName: toTrimmedString(row.GroupName),
                    members: membersMap.get(groupId) ?? [],
                    writers: writersMap.get(groupId) ?? [],
                    isEnabled: row.IsEnabled !== 0
                };
            }).filter((g) => g.groupId && g.groupName);
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] adminListCommunityGroups error:', message);
            return [];
        }
    }
    /** Create or fully replace a community group (name, members, writers). */
    async upsertCommunityGroup(config) {
        await this.ensureCommunityGroupsTables();
        const conn = await this.pool.getConnection();
        try {
            await conn.beginTransaction();
            await conn.execute(`INSERT INTO \`CommunityGroups\` (\`GroupId\`, \`GroupName\`, \`IsEnabled\`)
         VALUES (?, ?, ?)
         ON DUPLICATE KEY UPDATE
           \`GroupName\` = VALUES(\`GroupName\`),
           \`IsEnabled\` = VALUES(\`IsEnabled\`)`, [config.groupId, config.groupName, config.isEnabled !== false ? 1 : 0]);
            await conn.execute('DELETE FROM `CommunityGroupMembers` WHERE `GroupId` = ?', [config.groupId]);
            const validMembers = (config.members || []).filter(Boolean);
            if (validMembers.length > 0) {
                const ph = validMembers.map(() => '(?, ?)').join(', ');
                await conn.execute(`INSERT IGNORE INTO \`CommunityGroupMembers\` (\`GroupId\`, \`Phone\`) VALUES ${ph}`, validMembers.flatMap((p) => [config.groupId, p]));
            }
            await conn.execute('DELETE FROM `CommunityGroupWriters` WHERE `GroupId` = ?', [config.groupId]);
            const validWriters = (config.writers || []).filter(Boolean);
            if (validWriters.length > 0) {
                const ph = validWriters.map(() => '(?, ?)').join(', ');
                await conn.execute(`INSERT IGNORE INTO \`CommunityGroupWriters\` (\`GroupId\`, \`Phone\`) VALUES ${ph}`, validWriters.flatMap((p) => [config.groupId, p]));
            }
            await conn.commit();
            console.log('[MYSQL] upsertCommunityGroup:', config.groupId);
            return true;
        }
        catch (err) {
            await conn.rollback().catch(() => undefined);
            const message = String(err.message || '');
            console.warn('[MYSQL] upsertCommunityGroup warning:', config.groupId, message);
            return false;
        }
        finally {
            conn.release();
        }
    }
    /** Permanently delete a community group and all its members/writers. */
    async deleteCommunityGroup(groupId) {
        await this.ensureCommunityGroupsTables();
        try {
            const [result] = await this.pool.execute('DELETE FROM `CommunityGroups` WHERE `GroupId` = ?', [groupId]);
            const affected = result.affectedRows ?? 0;
            console.log('[MYSQL] deleteCommunityGroup:', groupId, 'affected=' + affected);
            return affected > 0;
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] deleteCommunityGroup warning:', groupId, message);
            return false;
        }
    }
    /** Enable or disable a community group (soft toggle). */
    async setCommunityGroupEnabled(groupId, enabled) {
        await this.ensureCommunityGroupsTables();
        try {
            const [result] = await this.pool.execute('UPDATE `CommunityGroups` SET `IsEnabled` = ? WHERE `GroupId` = ?', [enabled ? 1 : 0, groupId]);
            const affected = result.affectedRows ?? 0;
            console.log('[MYSQL] setCommunityGroupEnabled:', groupId, enabled, 'affected=' + affected);
            return affected > 0;
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] setCommunityGroupEnabled warning:', groupId, message);
            return false;
        }
    }
    // ─── MessageActivities audit table ──────────────────────────────────────────
    async ensureMessageActivitiesTable() {
        if (this.messageActivitiesTableReady)
            return;
        try {
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`MessageActivities\` (
          \`Id\` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
          \`ActionType\` VARCHAR(50) NOT NULL,
          \`MessageId\` VARCHAR(255) DEFAULT NULL,
          \`Sender\` VARCHAR(100) NOT NULL,
          \`Recipient\` VARCHAR(255) DEFAULT NULL,
          \`GroupId\` VARCHAR(255) DEFAULT NULL,
          \`Body\` TEXT DEFAULT NULL,
          \`ImageUrl\` TEXT DEFAULT NULL,
          \`FileUrl\` TEXT DEFAULT NULL,
          \`Emoji\` VARCHAR(50) DEFAULT NULL,
          \`TargetMessageId\` VARCHAR(255) DEFAULT NULL,
          \`ClientMsgId\` VARCHAR(64) DEFAULT NULL,
          \`Pts\` BIGINT DEFAULT NULL,
          \`Status\` ENUM('sent', 'delivered', 'read') NOT NULL DEFAULT 'sent',
          \`DeliveredAt\` DATETIME DEFAULT NULL,
          \`ReadAt\` DATETIME DEFAULT NULL,
          \`ActionTimestamp\` BIGINT NOT NULL,
          \`CreatedAt\` DATETIME DEFAULT CURRENT_TIMESTAMP,
          \`sentDateTime\` DATETIME(3) NULL DEFAULT NULL,
          \`receiveDateTime\` DATETIME(3) NULL DEFAULT NULL,
          \`readDateTime\` DATETIME(3) NULL DEFAULT NULL,
          PRIMARY KEY (\`Id\`),
          INDEX \`idx_ma_sender\` (\`Sender\`(50)),
          INDEX \`idx_ma_action_type\` (\`ActionType\`),
          INDEX \`idx_ma_message_id\` (\`MessageId\`(100)),
          INDEX \`idx_ma_group_id\` (\`GroupId\`(100)),
          INDEX \`idx_ma_created_at\` (\`CreatedAt\`),
          INDEX \`idx_msg_chat_order\` (\`GroupId\`(100), \`Recipient\`(100), \`Sender\`(50), \`sentDateTime\`, \`Id\`),
          INDEX \`idx_msg_status_lookup\` (\`Sender\`(50), \`Recipient\`(100), \`readDateTime\`, \`receiveDateTime\`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            for (const statement of [
                'ALTER TABLE `MessageActivities` ADD COLUMN `ClientMsgId` VARCHAR(64) DEFAULT NULL',
                'ALTER TABLE `MessageActivities` ADD COLUMN `Pts` BIGINT DEFAULT NULL',
                "ALTER TABLE `MessageActivities` ADD COLUMN `Status` ENUM('sent', 'delivered', 'read') NOT NULL DEFAULT 'sent'",
                'ALTER TABLE `MessageActivities` ADD COLUMN `DeliveredAt` DATETIME DEFAULT NULL',
                'ALTER TABLE `MessageActivities` ADD COLUMN `ReadAt` DATETIME DEFAULT NULL',
                'CREATE INDEX `idx_ma_client_msg_id` ON `MessageActivities` (`ClientMsgId`)',
                'CREATE INDEX `idx_ma_chat_pts` ON `MessageActivities` (`GroupId`, `Pts`)',
            ]) {
                try {
                    await this.pool.execute(statement);
                }
                catch (_) { /* already applied */ }
            }
            this.messageActivitiesTableReady = true;
            console.log('[MYSQL] MessageActivities table ensured.');
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureMessageActivitiesTable warning:', message);
        }
        await this.ensureMessageActivitiesLifecycleColumns();
        await this.ensureMessageActivitiesIdempotencyConstraints();
    }
    /**
     * Migration for pre-existing MessageActivities tables:
     *   • Adds `sentDateTime` / `receiveDateTime` / `readDateTime` DATETIME(3)
     *     lifecycle columns (safe no-op when they already exist).
     *   • Backfills `sentDateTime` from the epoch-ms `ActionTimestamp` (falling
     *     back to `CreatedAt`) so chronological ordering never drops history.
     *   • Creates the critical indexes that stop full-table scans (and the
     *     resulting `Lock wait timeout exceeded` errors) during bulk
     *     delivery/read status updates:
     *       - `idx_msg_messageid`     — instant `WHERE MessageId IN (...)` updates
     *       - `idx_msg_chat_order`    — chronological chat retrieval w/o filesort
     *       - `idx_msg_status_lookup` — bulk read/delivery watermark updates
     * Status updates only touch receiveDateTime/readDateTime — never the
     * `sentDateTime` / `ActionTimestamp` / `Id` sort keys.
     */
    async ensureMessageActivitiesLifecycleColumns() {
        if (this.messageActivitiesLifecycleReady)
            return;
        const columnStatements = [
            `ALTER TABLE \`MessageActivities\` ADD COLUMN \`sentDateTime\` DATETIME(3) NULL DEFAULT NULL`,
            `ALTER TABLE \`MessageActivities\` ADD COLUMN \`receiveDateTime\` DATETIME(3) NULL DEFAULT NULL`,
            `ALTER TABLE \`MessageActivities\` ADD COLUMN \`readDateTime\` DATETIME(3) NULL DEFAULT NULL`
        ];
        for (const statement of columnStatements) {
            try {
                await this.pool.execute(statement);
            }
            catch (err) {
                const code = err.code;
                const message = String(err.message || '');
                // ER_DUP_FIELDNAME = column already exists — expected on subsequent restarts.
                if (code !== 'ER_DUP_FIELDNAME' && !message.includes('Duplicate column')) {
                    console.warn('[MYSQL] MessageActivities lifecycle column warning:', message);
                }
            }
        }
        try {
            // Backfill legacy rows: ActionTimestamp is epoch milliseconds.
            await this.pool.execute(`UPDATE \`MessageActivities\`
         SET \`sentDateTime\` = COALESCE(FROM_UNIXTIME(\`ActionTimestamp\` / 1000), \`CreatedAt\`, NOW(3))
         WHERE \`sentDateTime\` IS NULL`);
        }
        catch (err) {
            console.warn('[MYSQL] MessageActivities sentDateTime backfill warning:', String(err.message || ''));
        }
        // Only create the dedicated MessageId index when no index already covers
        // MessageId (fresh tables ship with `idx_ma_message_id` — avoid duplicates).
        let hasMessageIdIndex = false;
        try {
            const [indexRows] = await this.pool.query(`SHOW INDEX FROM \`MessageActivities\` WHERE \`Column_name\` = 'MessageId'`);
            hasMessageIdIndex = Array.isArray(indexRows) && indexRows.length > 0;
        }
        catch (_idxErr) {
            // SHOW INDEX failure — fall through and attempt creation (dup-safe below).
        }
        const indexStatements = [
            // Fast chronological chat ordering without memory filesort.
            `CREATE INDEX \`idx_msg_chat_order\` ON \`MessageActivities\` (\`GroupId\`(100), \`Recipient\`(100), \`Sender\`(50), \`sentDateTime\`, \`Id\`)`,
            // Ultra-fast bulk read/delivery watermark updates.
            `CREATE INDEX \`idx_msg_status_lookup\` ON \`MessageActivities\` (\`Sender\`(50), \`Recipient\`(100), \`readDateTime\`, \`receiveDateTime\`)`
        ];
        if (!hasMessageIdIndex) {
            // Fast lookup by MessageId for instant status updates without table locks.
            indexStatements.unshift(`CREATE INDEX \`idx_msg_messageid\` ON \`MessageActivities\` (\`MessageId\`(100))`);
        }
        for (const statement of indexStatements) {
            try {
                await this.pool.execute(statement);
            }
            catch (err) {
                const code = err.code;
                const message = String(err.message || '');
                // ER_DUP_KEYNAME = index already exists — expected on subsequent restarts.
                if (code !== 'ER_DUP_KEYNAME' && !message.includes('Duplicate key name')) {
                    console.warn('[MYSQL] MessageActivities index warning:', message);
                }
            }
        }
        this.messageActivitiesLifecycleReady = true;
    }
    /**
    * Ensures idempotency constraint on MessageActivities:
    *   • Adds UNIQUE INDEX on ClientMsgId (allowing NULL for non-message activities)
    *   • Ensures Pts column for sequence-number ordering
    * This prevents duplicate message processing across server restarts or retries.
    */
    async ensureMessageActivitiesIdempotencyConstraints() {
        if (this.messageActivitiesIdempotencyReady)
            return;
        try {
            const [indexes] = await this.pool.query('SHOW INDEX FROM `MessageActivities` WHERE `Key_name` = ?', ['uk_client_msg_id_idempotency']);
            if (indexes.length === 0) {
                const [duplicates] = await this.pool.query(`SELECT 1 FROM \`MessageActivities\`
          WHERE \`ClientMsgId\` IS NOT NULL AND \`ClientMsgId\` != ''
          GROUP BY \`ClientMsgId\` HAVING COUNT(*) > 1 LIMIT 1`);
                if (duplicates.length > 0) {
                    console.warn('[MYSQL] Skipping MessageActivities idempotency index: duplicate historical ClientMsgId values need review and cleanup.');
                    this.messageActivitiesIdempotencyReady = true;
                    return;
                }
                await this.pool.execute('ALTER TABLE `MessageActivities` ADD UNIQUE INDEX `uk_client_msg_id_idempotency` (`ClientMsgId`)');
            }
            this.messageActivitiesIdempotencyReady = true;
            console.log('[MYSQL] MessageActivities idempotency constraint ensured.');
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureMessageActivitiesIdempotencyConstraints warning:', message);
        }
    }
    async insertMessageActivity(activity) {
        await this.ensureMessageActivitiesTable();
        const actionType = toTrimmedString(activity.actionType) || 'unknown';
        const messageId = toTrimmedString(activity.messageId) || null;
        const sender = toTrimmedString(activity.sender) || 'unknown';
        const recipient = toTrimmedString(activity.recipient) || null;
        const groupId = toTrimmedString(activity.groupId) || null;
        const body = activity.body != null ? String(activity.body) : null;
        const imageUrl = toTrimmedString(activity.imageUrl) || null;
        const fileUrl = toTrimmedString(activity.fileUrl) || null;
        const emoji = toTrimmedString(activity.emoji) || null;
        const targetMessageId = toTrimmedString(activity.targetMessageId) || null;
        const clientMsgId = toTrimmedString(activity.clientMsgId).slice(0, 64) || null;
        const pts = Number(activity.pts) > 0 ? Number(activity.pts) : null;
        const status = activity.status === 'delivered' || activity.status === 'read' ? activity.status : 'sent';
        const actionTimestamp = Number(activity.actionTimestamp) || Date.now();
        // sentDateTime mirrors the sender's dispatch time (== ActionTimestamp) and
        // is the immutable chronological sort key. receiveDateTime/readDateTime
        // start NULL and are stamped later by delivery/read acknowledgments.
        const sentDateTime = new Date(actionTimestamp);
        try {
            await this.pool.execute(`INSERT INTO \`MessageActivities\`
           (\`ActionType\`, \`MessageId\`, \`Sender\`, \`Recipient\`, \`GroupId\`, \`Body\`, \`ImageUrl\`, \`FileUrl\`, \`Emoji\`, \`TargetMessageId\`, \`ClientMsgId\`, \`Pts\`, \`Status\`, \`DeliveredAt\`, \`ReadAt\`, \`ActionTimestamp\`, \`sentDateTime\`)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, [actionType, messageId, sender, recipient, groupId, body, imageUrl, fileUrl, emoji, targetMessageId,
                clientMsgId, pts, status,
                activity.deliveredAt ? new Date(activity.deliveredAt) : null,
                activity.readAt ? new Date(activity.readAt) : null,
                actionTimestamp, sentDateTime]);
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] insertMessageActivity error:', message);
        }
    }
    /**
     * Atomically insert both MessageActivities (audit) and Logs (main storage) in a transaction.
     * This ensures that if either insert fails, both are rolled back, maintaining data consistency.
     * Handles MySQL UNIQUE constraint on clientMsgId by catching ER_DUP_ENTRY and returning
     * success (idempotent response) to the client.
     */
    async insertMessageActivityAndLog(activity, logPayload) {
        await this.ensureMessageActivitiesTable();
        const connection = await this.pool.getConnection();
        try {
            await connection.beginTransaction();
            // Insert into MessageActivities (audit log)
            const actionType = toTrimmedString(activity.actionType) || 'unknown';
            const messageId = toTrimmedString(activity.messageId) || null;
            const sender = toTrimmedString(activity.sender) || 'unknown';
            const recipient = toTrimmedString(activity.recipient) || null;
            const groupId = toTrimmedString(activity.groupId) || null;
            const body = activity.body != null ? String(activity.body) : null;
            const imageUrl = toTrimmedString(activity.imageUrl) || null;
            const fileUrl = toTrimmedString(activity.fileUrl) || null;
            const clientMsgId = toTrimmedString(activity.clientMsgId).slice(0, 64) || null;
            const pts = Number(activity.pts) > 0 ? Number(activity.pts) : null;
            const status = activity.status === 'delivered' || activity.status === 'read' ? activity.status : 'sent';
            const actionTimestamp = Number(activity.actionTimestamp) || Date.now();
            const sentDateTime = new Date(actionTimestamp);
            await connection.execute(`INSERT INTO \`MessageActivities\`
           (\`ActionType\`, \`MessageId\`, \`Sender\`, \`Recipient\`, \`GroupId\`, \`Body\`, \`ImageUrl\`, \`FileUrl\`, \`ClientMsgId\`, \`Pts\`, \`Status\`, \`ActionTimestamp\`, \`sentDateTime\`)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`, [actionType, messageId, sender, recipient, groupId, body, imageUrl, fileUrl, clientMsgId, pts, status, actionTimestamp, sentDateTime]);
            // Insert into Logs (main message store)
            const logsQuery = `INSERT INTO \`${this.tableName}\` (\`DateTime\`, \`ToUser\`, \`From\`, \`MsgID\`, \`Message Preview\`, \`SuccessOrFailed\`, \`ErrorMessageOrSuccessCount\`, \`RecipientAuthJSON\`, \`ImageUrl\`, \`FileUrl\`, \`GroupSenderName\`, \`sentDateTime\`, \`receiveDateTime\`, \`pts\`)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`;
            const dateTime = new Date();
            const sentDT = logPayload.sentDateTime ? new Date(logPayload.sentDateTime) : dateTime;
            const receiveDT = logPayload.receiveDateTime ? new Date(logPayload.receiveDateTime) : dateTime;
            await connection.execute(logsQuery, [
                dateTime,
                logPayload.recipient || null,
                logPayload.sender || 'System',
                logPayload.msgId,
                logPayload.message || '',
                logPayload.status || 'Sent',
                logPayload.details || '',
                logPayload.recipientAuthJson || '',
                logPayload.imageUrl || null,
                logPayload.fileUrl || null,
                logPayload.groupSenderName || null,
                sentDT,
                receiveDT,
                logPayload.pts || null
            ]);
            await connection.commit();
            return { success: true, isDuplicate: false };
        }
        catch (error) {
            await connection.rollback();
            const errCode = error.code;
            const errMsg = String(error.message || '');
            // MySQL UNIQUE constraint on ClientMsgId — this is expected for retried requests
            if (errCode === 'ER_DUP_ENTRY' && errMsg.includes('uk_client_msg_id_idempotency')) {
                console.log(`[MYSQL] Duplicate clientMsgId detected (idempotent) — returning success`);
                return { success: true, isDuplicate: true };
            }
            console.error('[MYSQL] insertMessageActivityAndLog transaction error:', errMsg);
            return { success: false, isDuplicate: false, error: errMsg };
        }
        finally {
            connection.release();
        }
    }
    async markMessageDelivered(messageId, deliveredAt = Date.now()) {
        await this.ensureMessageActivitiesTable();
        await this.pool.execute('UPDATE `MessageActivities` SET `Status` = IF(`Status` = "read", "read", "delivered"), `DeliveredAt` = COALESCE(`DeliveredAt`, ?) WHERE `MessageId` = ?', [new Date(deliveredAt), messageId]);
    }
    async markMessagesRead(messageIds, readAt = Date.now()) {
        await this.ensureMessageActivitiesTable();
        const ids = messageIds.map((id) => toTrimmedString(id)).filter(Boolean);
        if (!ids.length)
            return;
        const placeholders = ids.map(() => '?').join(', ');
        await this.pool.execute(`UPDATE \`MessageActivities\` SET \`Status\` = 'read', \`ReadAt\` = COALESCE(\`ReadAt\`, ?) WHERE \`MessageId\` IN (${placeholders})`, [new Date(readAt), ...ids]);
    }
    /**
     * Batch delivery acknowledgment on the MessageActivities audit table.
     * Stamps `receiveDateTime` for the given messageIds in ONE indexed query
     * (uses the MessageId index) instead of N+1 per-message updates — this is
     * what previously caused `Lock wait timeout exceeded` full-table scans.
     * COALESCE preserves the earliest recorded delivery time, and the
     * `sentDateTime`/`ActionTimestamp` sort keys are never touched.
     */
    async markActivitiesDelivered(recipient, messageIds) {
        await this.ensureMessageActivitiesTable();
        const safeRecipient = toTrimmedString(recipient).toLowerCase();
        const safeIds = Array.isArray(messageIds)
            ? [...new Set(messageIds.map((id) => toTrimmedString(id)).filter(Boolean))].slice(0, 500)
            : [];
        if (!safeRecipient || !safeIds.length)
            return 0;
        try {
            const placeholders = safeIds.map(() => '?').join(', ');
            const sql = `UPDATE \`MessageActivities\`
        SET \`receiveDateTime\` = COALESCE(\`receiveDateTime\`, NOW(3))
        WHERE \`ActionType\` IN ('message', 'queue-message')
          AND \`MessageId\` IN (${placeholders})
          AND LOWER(\`Sender\`) != ?
          AND \`receiveDateTime\` IS NULL`;
            const [result] = await this.pool.execute(sql, [...safeIds, safeRecipient]);
            return result.affectedRows || 0;
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] markActivitiesDelivered error:', message);
            return 0;
        }
    }
    /**
     * Watermark read acknowledgment on the MessageActivities audit table.
     * When a user opens a chat, all pending messages addressed to them in that
     * chat are marked read (and implicitly delivered) in ONE indexed query.
     * Only `readDateTime`/`receiveDateTime` are mutated — never the
     * `sentDateTime`/`ActionTimestamp`/`Id` sort keys, so message order can
     * never reshuffle because of a status update.
     */
    async markActivitiesRead(reader, chatId) {
        await this.ensureMessageActivitiesTable();
        const safeReader = toTrimmedString(reader).toLowerCase();
        const safeChatId = toTrimmedString(chatId).toLowerCase();
        if (!safeReader || !safeChatId)
            return 0;
        try {
            // Chat semantics: for group messages GroupId = chatId; for direct
            // messages Sender = chatId and Recipient contains the reader.
            const sql = `UPDATE \`MessageActivities\`
        SET \`readDateTime\` = COALESCE(\`readDateTime\`, NOW(3)),
            \`receiveDateTime\` = COALESCE(\`receiveDateTime\`, NOW(3))
        WHERE \`ActionType\` IN ('message', 'queue-message')
          AND \`readDateTime\` IS NULL
          AND LOWER(\`Sender\`) != ?
          AND (
            LOWER(\`GroupId\`) = ?
            OR (LOWER(\`Sender\`) = ? AND (LOWER(\`Recipient\`) = ? OR \`Recipient\` LIKE ?))
          )`;
            const [result] = await this.pool.execute(sql, [
                safeReader,
                safeChatId,
                safeChatId, safeReader, `%${safeReader}%`
            ]);
            return result.affectedRows || 0;
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] markActivitiesRead error:', message);
            return 0;
        }
    }
    async getAllMessageActivities() {
        await this.ensureMessageActivitiesTable();
        try {
            const [rows] = await this.pool.execute(`SELECT * FROM \`MessageActivities\` ORDER BY \`Id\` ASC`);
            return rows;
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] getAllMessageActivities error:', message);
            return [];
        }
    }
    // Return action records (edit-action, reaction, delete-action) from
    // MessageActivities for the given user so the Flutter poll can restore
    // edits and reactions after a fresh sync.  Only the three action types
    // that the Flutter client needs to re-apply are returned; read-receipts
    // and group-update are omitted (they are handled by other mechanisms).
    async getMessageActivitiesForUser(user, options = {}) {
        await this.ensureMessageActivitiesTable();
        const requestedUser = normalizePhone(user);
        if (!requestedUser)
            return [];
        const limit = Math.max(1, Math.min(toPositiveInteger(options.limit, 2000), 5000));
        const offset = Math.max(0, toPositiveInteger(options.offset, 0));
        const sinceTimestamp = Number(options.since) || 0;
        const includeActions = options.includeActions !== false;
        const includeMessages = options.includeMessages === true;
        const allowedGroupIds = Array.isArray(options.allowedGroupIds)
            ? options.allowedGroupIds.map((gid) => toTrimmedString(gid)).filter(Boolean)
            : [];
        const actionTypes = [];
        if (includeActions) {
            actionTypes.push('edit-action', 'reaction', 'delete-action');
        }
        if (includeMessages) {
            actionTypes.push('message', 'queue-message');
        }
        if (!actionTypes.length)
            return [];
        try {
            const actionTypePlaceholders = actionTypes.map(() => '?').join(', ');
            let sql = `SELECT
          \`Id\`              AS id,
          \`ActionType\`      AS actionType,
          \`MessageId\`       AS messageId,
          \`Sender\`          AS sender,
          \`Recipient\`       AS recipient,
          \`GroupId\`         AS groupId,
          \`Body\`            AS body,
          \`ImageUrl\`        AS imageUrl,
          \`FileUrl\`         AS fileUrl,
          \`Emoji\`           AS emoji,
          \`TargetMessageId\` AS targetMessageId,
          \`ClientMsgId\`     AS clientMsgId,
          \`Status\`          AS status,
          \`ActionTimestamp\` AS actionTimestamp,
          \`sentDateTime\`    AS sentDateTime,
          \`receiveDateTime\` AS receiveDateTime,
          \`readDateTime\`    AS readDateTime
        FROM \`MessageActivities\`
        WHERE \`ActionType\` IN (${actionTypePlaceholders})
          AND (\`Sender\` = ? OR \`Recipient\` = ? OR \`Recipient\` LIKE ?`;
            const params = [
                ...actionTypes,
                requestedUser,
                requestedUser,
                `%${requestedUser}%`,
            ];
            if (allowedGroupIds.length > 0) {
                const groupPlaceholders = allowedGroupIds.map(() => '?').join(', ');
                sql += ` OR \`GroupId\` IN (${groupPlaceholders})`;
                params.push(...allowedGroupIds);
            }
            sql += `)`;
            if (sinceTimestamp > 0) {
                sql += ` AND \`ActionTimestamp\` > ?`;
                params.push(sinceTimestamp);
            }
            const beforeTimestamp = Number(options.beforeTimestamp) || 0;
            if (beforeTimestamp > 0) {
                sql += ` AND \`ActionTimestamp\` < ?`;
                params.push(beforeTimestamp);
            }
            const chatFilter = toTrimmedString(options.chatId);
            if (chatFilter) {
                sql += ` AND (\`GroupId\` = ? OR ((\`GroupId\` IS NULL OR \`GroupId\` = '') AND (\`Sender\` = ? OR \`Recipient\` = ?)))`;
                params.push(chatFilter, chatFilter, chatFilter);
            }
            if (includeMessages) {
                // Full-sync mode paginates newest-first to mirror the historical Logs-table paging.
                // Secondary `Id` key keeps the order strictly monotonic and stable —
                // status updates never mutate ActionTimestamp/sentDateTime/Id, so
                // delivery/read receipts can never reshuffle message order.
                sql += ` ORDER BY \`ActionTimestamp\` DESC, \`Id\` DESC LIMIT ?, ?`;
                params.push(offset, limit);
            }
            else if (offset > 0) {
                // Backward-compatible actions-only mode (used by incremental sync callers).
                sql += ` ORDER BY \`ActionTimestamp\` ASC, \`Id\` ASC LIMIT ?, ?`;
                params.push(offset, limit);
            }
            else {
                // Preserve historical ordering for existing callers that did not use offset.
                sql += ` ORDER BY \`ActionTimestamp\` ASC, \`Id\` ASC LIMIT ?`;
                params.push(limit);
            }
            const [rows] = await this.pool.query(sql, params);
            const typedRows = rows;
            return typedRows.map((row) => {
                const actionType = String(row.actionType || '').toLowerCase();
                const ts = Number(row.actionTimestamp) || Date.now();
                const msgId = String(row.messageId || '').trim();
                const sender = normalizePhone(String(row.sender || '').trim()) ||
                    String(row.sender || '').trim();
                const targetMsgId = String(row.targetMessageId || '').trim();
                const groupId = String(row.groupId || '').trim();
                const recipient = String(row.recipient || '').trim();
                const record = {
                    id: msgId || (row.id ? `ma-${row.id}` : `ma-${ts}`),
                    type: actionType,
                    messageId: msgId,
                    clientMsgId: toTrimmedString(row.clientMsgId) || undefined,
                    status: toTrimmedString(row.status) || undefined,
                    sender,
                    toUser: recipient || undefined,
                    recipient: requestedUser,
                    groupId: groupId || undefined,
                    timestamp: ts,
                };
                if (actionType === 'edit-action') {
                    record.body = String(row.body || '').trim() || undefined;
                    record.editedAt = ts;
                }
                else if (actionType === 'reaction') {
                    record.targetMessageId = targetMsgId || undefined;
                    record.emoji = String(row.emoji || '').trim() || undefined;
                    // reactor = sender for reactions
                    record.reactor = sender;
                }
                else if (actionType === 'delete-action') {
                    record.deletedAt = ts;
                }
                else {
                    record.body = String(row.body || '').trim() || undefined;
                    record.message = record.body;
                    record.messagePreview = record.body;
                    record.imageUrl = String(row.imageUrl || '').trim() || undefined;
                    record.fileUrl = String(row.fileUrl || '').trim() || undefined;
                    // Lifecycle timestamps (epoch ms) drive the client's chronological
                    // sort (sentDateTime) and the sent/delivered/read tick state.
                    record.sentDateTime = parseFlexibleTimestamp(row.sentDateTime) || ts;
                    const receiveDateTime = parseFlexibleTimestamp(row.receiveDateTime);
                    if (receiveDateTime > 0)
                        record.receiveDateTime = receiveDateTime;
                    const readDateTime = parseFlexibleTimestamp(row.readDateTime);
                    if (readDateTime > 0)
                        record.readDateTime = readDateTime;
                    if (groupId && sender) {
                        record.groupSenderName = sender;
                    }
                }
                return record;
            });
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] getMessageActivitiesForUser error:', message);
            return [];
        }
    }
    // Return a map of messageId → senderPhone for group messages in
    // MessageActivities where the sender is NOT the requesting user.
    // Used by the /messages/logs endpoint to supplement groupSenderName
    // for Logs rows whose GroupSenderName column is null/empty.
    //
    // NOTE: For group messages MessageActivities.Recipient stores the groupId,
    // not the individual user's phone — so filtering by Recipient would always
    // return zero rows.  Relevancy is guaranteed by the messageId cross-reference
    // in message.controller.js: only messageIds already present in the user's
    // Logs (scoped by getLogsMessagesForUser) are ever looked up in this map.
    async getGroupMessageSendersByMessageId(user, options = {}) {
        await this.ensureMessageActivitiesTable();
        const requestedUser = normalizePhone(user);
        if (!requestedUser)
            return new Map();
        // When an explicit set of message IDs is provided, query exactly those rows.
        // This is the primary code path used by /messages/logs so that the result
        // always covers the messages that are about to be returned, regardless of
        // how many total group messages exist in MessageActivities.
        const messageIds = Array.isArray(options.messageIds)
            ? options.messageIds.filter(id => typeof id === 'string' && id.trim()).slice(0, 1000)
            : [];
        try {
            let sql;
            let params;
            if (messageIds.length > 0) {
                // Targeted query: only return rows whose MessageId is in the provided list.
                // No ORDER BY / LIMIT needed — the list size is already bounded by the
                // caller (number of Logs records per request page, typically ≤ 700).
                const placeholders = messageIds.map(() => '?').join(', ');
                sql = `SELECT
            \`MessageId\` AS messageId,
            \`Sender\`    AS sender
          FROM \`MessageActivities\`
          WHERE \`ActionType\` = 'message'
            AND \`GroupId\` IS NOT NULL AND \`GroupId\` != ''
            AND \`Sender\` != ?
            AND \`MessageId\` IN (${placeholders})`;
                params = [requestedUser, ...messageIds];
            }
            else {
                // Fallback (no messageIds supplied): return the most-recent N rows so
                // that the map is biased toward recent messages.
                const limit = Math.max(1, Math.min(toPositiveInteger(options.limit, 5000), 10000));
                const sinceTimestamp = Number(options.since) || 0;
                sql = `SELECT
            \`MessageId\` AS messageId,
            \`Sender\`    AS sender
          FROM \`MessageActivities\`
          WHERE \`ActionType\` = 'message'
            AND \`GroupId\` IS NOT NULL AND \`GroupId\` != ''
            AND \`Sender\` != ?`;
                params = [requestedUser];
                if (sinceTimestamp > 0) {
                    sql += ` AND \`ActionTimestamp\` > ?`;
                    params.push(sinceTimestamp);
                }
                sql += ` ORDER BY \`ActionTimestamp\` DESC LIMIT ?`;
                params.push(limit);
            }
            const [rows] = await this.pool.query(sql, params);
            const typedRows = rows;
            const result = new Map();
            for (const row of typedRows) {
                const msgId = toTrimmedString(row.messageId);
                // Prefer the normalized phone form; fall back to the raw value so
                // non-phone senders (e.g. service accounts) are still captured.
                const rawSender = toTrimmedString(row.sender);
                const sender = normalizePhone(rawSender) || rawSender;
                if (msgId && sender) {
                    result.set(msgId, sender);
                }
            }
            return result;
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] getGroupMessageSendersByMessageId error:', message);
            return new Map();
        }
    }
    // ─── Server State persistence (replaces file-based state.json) ───────────────
    async ensureServerStateTable() {
        if (this.serverStateTableReady)
            return;
        try {
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`ServerState\` (
          \`StateKey\` VARCHAR(100) NOT NULL,
          \`StateValue\` LONGTEXT NOT NULL,
          \`UpdatedAt\` DATETIME DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
          PRIMARY KEY (\`StateKey\`)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            this.serverStateTableReady = true;
            console.log('[MYSQL] ServerState table ensured.');
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureServerStateTable warning:', message);
        }
    }
    async loadServerState() {
        await this.ensureServerStateTable();
        try {
            const [rows] = await this.pool.execute('SELECT `StateKey`, `StateValue` FROM `ServerState`');
            if (!rows.length)
                return null;
            const stateMap = new Map();
            for (const row of rows) {
                stateMap.set(toTrimmedString(row.StateKey), String(row.StateValue ?? '{}'));
            }
            const parseValue = (key, fallback) => {
                const raw = stateMap.get(key);
                if (!raw)
                    return fallback;
                try {
                    const parsed = JSON.parse(raw);
                    return (parsed && typeof parsed === 'object') ? parsed : fallback;
                }
                catch {
                    return fallback;
                }
            };
            return {
                unreadCounts: parseValue('unreadCounts', {}),
                groups: parseValue('groups', {}),
                deviceSubscriptionsByUser: parseValue('deviceSubscriptionsByUser', {}),
                shuttleReminderSentAtByKey: parseValue('shuttleReminderSentAtByKey', {})
            };
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] loadServerState error:', message);
            return null;
        }
    }
    async persistServerState(state) {
        await this.ensureServerStateTable();
        const entries = [
            ['unreadCounts', state.unreadCounts ?? {}],
            ['groups', state.groups ?? {}],
            ['deviceSubscriptionsByUser', state.deviceSubscriptionsByUser ?? {}],
            ['shuttleReminderSentAtByKey', state.shuttleReminderSentAtByKey ?? {}]
        ];
        const conn = await this.pool.getConnection();
        try {
            await conn.beginTransaction();
            for (const [key, value] of entries) {
                const jsonPayload = JSON.stringify(value);
                await conn.execute(`INSERT INTO \`ServerState\` (\`StateKey\`, \`StateValue\`)
           VALUES (?, ?)
           ON DUPLICATE KEY UPDATE \`StateValue\` = VALUES(\`StateValue\`)`, [key, jsonPayload]);
            }
            await conn.commit();
        }
        catch (err) {
            await conn.rollback().catch(() => undefined);
            const message = String(err.message || '');
            console.error('[MYSQL] persistServerState error:', message);
            throw err;
        }
        finally {
            conn.release();
        }
    }
    async ensureSubscribeTable() {
        try {
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`Subscribe\` (
          \`RowID\` INT AUTO_INCREMENT UNIQUE,
          \`DateTimeRegistration\` DATETIME NULL,
          \`User\` VARCHAR(50) NOT NULL PRIMARY KEY,
          \`PushType\` VARCHAR(255) NULL,
          \`AuthJson\` TEXT NULL,
          \`AuthJsonPc\` TEXT NULL,
          \`FullName\` VARCHAR(255) NULL,
          \`Staus\` VARCHAR(255) NULL,
          \`ExeptionStatus\` VARCHAR(255) NULL,
          \`ExeptionName\` VARCHAR(255) NULL,
          \`Upic\` VARCHAR(255) NULL,
          \`2FA\` VARCHAR(255) NULL,
          \`FlutterMobile\` TEXT NULL,
          \`FlutterWeb\` TEXT NULL,
          \`YearOfBirth\` VARCHAR(255) NULL,
          \`UserName\` VARCHAR(255) NULL,
          \`EmployeeID\` VARCHAR(255) NULL,
          \`DirectoryStatusManaged\` TINYINT NOT NULL DEFAULT 0,
          \`UpdatedAt\` DATETIME DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            try {
                await this.pool.execute('SELECT `RowID` FROM `Subscribe` LIMIT 1');
            }
            catch (err) {
                console.log('[MYSQL] RowID column missing in Subscribe, adding it...');
                await this.pool.execute('ALTER TABLE `Subscribe` ADD COLUMN `RowID` INT AUTO_INCREMENT UNIQUE FIRST');
            }
            // The User key is needed for upserts, but replacing the PRIMARY KEY can
            // break an existing AUTO_INCREMENT RowID. Preserve the current primary
            // key and ensure User has a unique index instead.
            try {
                const [indexes] = await this.pool.query('SHOW INDEX FROM `Subscribe`');
                const hasUniqueUserIndex = indexes.some((index) => String(index.Column_name || index.column_name || '').toLowerCase() === 'user' &&
                    Number(index.Non_unique ?? index.non_unique) === 0);
                if (!hasUniqueUserIndex) {
                    console.log('[MYSQL] Ensuring Subscribe.User has a unique index...');
                    await this.pool.execute(`
            DELETE s1 FROM \`Subscribe\` s1
            INNER JOIN \`Subscribe\` s2
            ON s1.\`User\` = s2.\`User\` AND s1.\`RowID\` < s2.\`RowID\`
          `);
                    await this.pool.execute('ALTER TABLE `Subscribe` ADD UNIQUE INDEX `idx_subscribe_user` (`User`)');
                }
            }
            catch (pkErr) {
                console.warn('[MYSQL] Subscribe.User unique-index check warning:', pkErr.message || pkErr);
            }
            // Dynamically verify and add any other missing columns to handle schema drift
            try {
                const [columns] = await this.pool.query('SHOW COLUMNS FROM `Subscribe`');
                const existingCols = new Set(columns.map((c) => String(c.Field || c.field || '').toLowerCase()));
                const expectedColumns = [
                    { name: 'DateTimeRegistration', type: 'DATETIME NULL' },
                    { name: 'PushType', type: 'VARCHAR(255) NULL' },
                    { name: 'AuthJson', type: 'TEXT NULL' },
                    { name: 'AuthJsonPc', type: 'TEXT NULL' },
                    { name: 'FullName', type: 'VARCHAR(255) NULL' },
                    { name: 'Staus', type: 'VARCHAR(255) NULL' },
                    { name: 'ExeptionStatus', type: 'VARCHAR(255) NULL' },
                    { name: 'ExeptionName', type: 'VARCHAR(255) NULL' },
                    { name: 'Upic', type: 'VARCHAR(255) NULL' },
                    { name: '2FA', type: 'VARCHAR(255) NULL' },
                    { name: 'FlutterMobile', type: 'TEXT NULL' },
                    { name: 'FlutterWeb', type: 'TEXT NULL' },
                    { name: 'YearOfBirth', type: 'VARCHAR(255) NULL' },
                    { name: 'UserName', type: 'VARCHAR(255) NULL' },
                    { name: 'EmployeeID', type: 'VARCHAR(255) NULL' },
                    { name: 'DirectoryStatusManaged', type: 'TINYINT NOT NULL DEFAULT 0' },
                    { name: 'UpdatedAt', type: 'DATETIME DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP' },
                ];
                for (const col of expectedColumns) {
                    if (!existingCols.has(col.name.toLowerCase())) {
                        console.log(`[MYSQL] Column ${col.name} missing in Subscribe, adding it...`);
                        try {
                            await this.pool.execute(`ALTER TABLE \`Subscribe\` ADD COLUMN \`${col.name}\` ${col.type}`);
                        }
                        catch (alterErr) {
                            console.error(`[MYSQL] Failed to add column ${col.name}:`, alterErr);
                        }
                    }
                }
            }
            catch (colErr) {
                console.warn('[MYSQL] ensureSubscribeTable schema check warning:', colErr);
            }
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureSubscribeTable warning:', message);
        }
    }
    async syncSubscribeRows(rows) {
        await this.ensureSubscribeTable();
        if (!rows.length)
            return;
        const query = `
      INSERT INTO \`Subscribe\` (
        \`DateTimeRegistration\`, \`User\`, \`PushType\`, \`AuthJson\`, \`AuthJsonPc\`,
        \`FullName\`, \`Staus\`, \`ExeptionStatus\`, \`ExeptionName\`, \`Upic\`,
        \`2FA\`, \`FlutterMobile\`, \`FlutterWeb\`, \`YearOfBirth\`, \`UserName\`
      ) VALUES ?
      ON DUPLICATE KEY UPDATE
        \`DateTimeRegistration\` = VALUES(\`DateTimeRegistration\`),
        \`PushType\` = VALUES(\`PushType\`),
        \`AuthJson\` = VALUES(\`AuthJson\`),
        \`AuthJsonPc\` = VALUES(\`AuthJsonPc\`),
        \`FullName\` = IF(\`DirectoryStatusManaged\` = 1, \`FullName\`, VALUES(\`FullName\`)),
        \`Staus\` = IF(\`DirectoryStatusManaged\` = 1, \`Staus\`, VALUES(\`Staus\`)),
        \`ExeptionStatus\` = VALUES(\`ExeptionStatus\`),
        \`ExeptionName\` = VALUES(\`ExeptionName\`),
        \`Upic\` = VALUES(\`Upic\`),
        \`2FA\` = VALUES(\`2FA\`),
        \`FlutterMobile\` = VALUES(\`FlutterMobile\`),
        \`FlutterWeb\` = VALUES(\`FlutterWeb\`),
        \`YearOfBirth\` = IF(\`DirectoryStatusManaged\` = 1, \`YearOfBirth\`, VALUES(\`YearOfBirth\`)),
        \`UserName\` = IF(\`DirectoryStatusManaged\` = 1, \`UserName\`, VALUES(\`UserName\`))
    `;
        const values = rows.map(r => {
            let dt = null;
            if (r.dateTimeRegistration) {
                const parsed = Date.parse(r.dateTimeRegistration);
                if (Number.isFinite(parsed) && parsed > 0) {
                    dt = new Date(parsed);
                }
            }
            return [
                dt,
                toTrimmedString(r.user),
                toTrimmedString(r.pushType) || null,
                toTrimmedString(r.authJson),
                toTrimmedString(r.authJsonPc),
                toTrimmedString(r.fullName) || null,
                toTrimmedString(r.staus) || null,
                toTrimmedString(r.exeptionStatus) || null,
                toTrimmedString(r.exeptionName) || null,
                toTrimmedString(r.upic) || null,
                toTrimmedString(r.twoFA || r['2fa'] || r['2FA']) || null,
                toTrimmedString(r.flutterMobile) || null,
                toTrimmedString(r.flutterWeb) || null,
                toTrimmedString(r.yearOfBirth) || null,
                toTrimmedString(r.userName) || null
            ];
        }).filter(row => row[1]);
        if (values.length > 0) {
            await this.pool.query(query, [values]);
        }
    }
    async loadSubscriptions(usernames) {
        await this.ensureSubscribeTable();
        try {
            let query = 'SELECT `User`, `PushType`, `AuthJson`, `AuthJsonPc` FROM `Subscribe`';
            let params = [];
            if (usernames && usernames.length > 0) {
                query += ' WHERE `User` IN (?)';
                params.push(usernames);
            }
            const [rows] = await this.pool.query(query, params);
            const subscriptions = [];
            rows.forEach((row) => {
                const user = String(row.User || '').trim();
                if (row.AuthJson) {
                    try {
                        const subObj = JSON.parse(row.AuthJson);
                        subObj.username = user;
                        subObj.type = 'mobile';
                        if (subObj.endpoint) {
                            subscriptions.push(subObj);
                        }
                    }
                    catch (_e) {
                        // ignore
                    }
                }
                if (row.AuthJsonPc) {
                    try {
                        const subObjPC = JSON.parse(row.AuthJsonPc);
                        subObjPC.username = user;
                        subObjPC.type = 'pc';
                        if (subObjPC.endpoint) {
                            subscriptions.push(subObjPC);
                        }
                    }
                    catch (_e) {
                        // ignore
                    }
                }
            });
            return subscriptions;
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] loadSubscriptions error:', message);
            return [];
        }
    }
    async checkAuth(username) {
        await this.ensureSubscribeTable();
        try {
            const normalized = String(username).trim();
            const [rows] = await this.pool.query('SELECT `FullName`, `Staus`, `ExeptionStatus` FROM `Subscribe` WHERE `User` = ?', [normalized]);
            if (!rows || rows.length === 0) {
                return { status: 'error', message: 'User not registered', isActive: false };
            }
            const row = rows[0];
            // These columns can be numeric, so a plain `||` fallback would drop 0.
            const status = toTrimmedString(row.Staus);
            const exceptionStatus = toTrimmedString(row.ExeptionStatus);
            const fullName = String(row.FullName || '').trim();
            if (status === '1' || exceptionStatus === '1') {
                return { status: 'success', fullName, isActive: true };
            }
            const isRestricted = status === '0' && (exceptionStatus === '' || exceptionStatus === '0');
            if (isRestricted) {
                if ((await this.findRestrictedUsers([normalized])).size === 0) {
                    return { status: 'success', fullName, isActive: true };
                }
                return { status: 'success', fullName, isActive: true, isRestricted: true };
            }
            return { status: 'error', message: 'User inactive', isActive: false };
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] checkAuth error:', message);
            return { status: 'error', message: 'Database query failed', isActive: false };
        }
    }
    /**
     * Store a login OTP code in the Subscribe table's `2FA` column.
     * Format: "<code>|<expiresAtEpochMs>" so the code is TTL-bound.
     * Much faster than the Google-Sheet round-trip and survives server restarts.
     */
    async setAuthCode(username, code, ttlSeconds) {
        await this.ensureSubscribeTable();
        const normalized = toTrimmedString(username);
        const normalizedCode = toTrimmedString(code);
        if (!normalized || !normalizedCode)
            return false;
        const ttl = Math.max(60, Number(ttlSeconds) || 300);
        const expiresAt = Date.now() + ttl * 1000;
        try {
            const identifiers = Array.from(new Set([normalized, normalized.toLowerCase(), normalizePhone(normalized)].filter(Boolean)));
            const placeholders = identifiers.map(() => '?').join(', ');
            const [result] = await this.pool.execute(`UPDATE \`Subscribe\` SET \`2FA\` = ? WHERE \`User\` IN (${placeholders})`, [`${normalizedCode}|${expiresAt}`, ...identifiers]);
            return (result.affectedRows || 0) > 0;
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] setAuthCode error:', message);
            return false;
        }
    }
    /**
     * Verify a login OTP code against the Subscribe table's `2FA` column.
     * Accepts both the "<code>|<expiresAt>" format written by setAuthCode and a
     * bare code written by external tooling (no expiry — treated as valid).
     * Single-use: the column is cleared immediately after a successful match.
     * Returns 'verified' | 'mismatch' | 'unavailable'.
     */
    async verifyAuthCode(username, code) {
        await this.ensureSubscribeTable();
        const normalized = toTrimmedString(username);
        const normalizedCode = toTrimmedString(code);
        if (!normalized || !normalizedCode)
            return 'mismatch';
        try {
            const identifiers = Array.from(new Set([normalized, normalized.toLowerCase(), normalizePhone(normalized)].filter(Boolean)));
            const placeholders = identifiers.map(() => '?').join(', ');
            const [rows] = await this.pool.query(`SELECT \`User\`, \`2FA\` AS twoFA FROM \`Subscribe\` WHERE \`User\` IN (${placeholders})`, identifiers);
            if (!rows || rows.length === 0)
                return 'unavailable';
            for (const row of rows) {
                const stored = toTrimmedString(row.twoFA);
                if (!stored)
                    continue;
                const separatorIndex = stored.indexOf('|');
                const storedCode = separatorIndex >= 0 ? stored.slice(0, separatorIndex).trim() : stored;
                const expiresAt = separatorIndex >= 0 ? Number(stored.slice(separatorIndex + 1)) : 0;
                if (expiresAt > 0 && Date.now() > expiresAt) {
                    continue; // expired code — treat as no match
                }
                if (storedCode && storedCode === normalizedCode) {
                    // Single-use: clear the code so it can never be replayed.
                    const matchedUser = toTrimmedString(row.User);
                    try {
                        await this.pool.execute('UPDATE `Subscribe` SET `2FA` = NULL WHERE `User` = ?', [matchedUser]);
                    }
                    catch (_clearErr) {
                        // Non-fatal: expiry still bounds the code's lifetime.
                    }
                    return 'verified';
                }
            }
            return 'mismatch';
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] verifyAuthCode error:', message);
            return 'unavailable';
        }
    }
    async lookupUserByWindowsUsername(windowsUser) {
        await this.ensureSubscribeTable();
        try {
            const normalized = String(windowsUser).trim();
            const [rows] = await this.pool.query('SELECT `User` FROM `Subscribe` WHERE `UserName` = ? LIMIT 1', [normalized]);
            if (rows && rows.length > 0) {
                return { user: String(rows[0].User || '').trim() };
            }
            return null;
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] lookupUserByWindowsUsername error:', message);
            return null;
        }
    }
    async updateSubscribeUserProfilePicture(userCandidates, upic) {
        await this.ensureSubscribeTable();
        try {
            const normalizedUpic = toTrimmedString(upic);
            if (!normalizedUpic) {
                return null;
            }
            const candidateValues = Array.isArray(userCandidates) ? userCandidates : [userCandidates];
            const identifiers = Array.from(new Set(candidateValues.flatMap((value) => {
                const trimmed = toTrimmedString(value);
                const normalizedPhone = normalizePhone(trimmed);
                return [trimmed, trimmed.toLowerCase(), normalizedPhone].filter(Boolean);
            })));
            if (!identifiers.length) {
                return null;
            }
            const placeholders = identifiers.map(() => '?').join(', ');
            const [rows] = await this.pool.query(`SELECT \`User\` FROM \`Subscribe\`
         WHERE \`User\` IN (${placeholders}) OR \`UserName\` IN (${placeholders})
         ORDER BY CASE WHEN \`User\` IN (${placeholders}) THEN 0 ELSE 1 END, \`UpdatedAt\` DESC, \`RowID\` DESC
         LIMIT 1`, [...identifiers, ...identifiers, ...identifiers]);
            const matchedUser = rows && rows.length > 0
                ? toTrimmedString(rows[0].User)
                : '';
            if (!matchedUser) {
                return null;
            }
            const [result] = await this.pool.execute('UPDATE `Subscribe` SET `Upic` = ? WHERE `User` = ?', [normalizedUpic, matchedUser]);
            if (!result || Number(result.affectedRows || 0) < 1) {
                return null;
            }
            return {
                user: matchedUser,
                upic: normalizedUpic,
            };
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] updateSubscribeUserProfilePicture error:', message);
            throw err;
        }
    }
    async getSubscribeNameByUser(user) {
        const key = String(user || '').trim();
        if (!key)
            return '';
        await this.ensureSubscribeTable();
        try {
            const [rows] = await this.pool.query('SELECT `FullName`, `ExeptionName` FROM `Subscribe` WHERE `User` = ? LIMIT 1', [key]);
            if (!rows || rows.length === 0)
                return '';
            const clean = (v) => {
                const t = String(v == null ? '' : v);
                const i = t.indexOf('(');
                const s = (i >= 0 ? t.slice(0, i) : t).trim();
                return s.toLowerCase() === 'undefined' || s.toLowerCase() === 'null' ? '' : s;
            };
            return clean(rows[0].FullName) || clean(rows[0].ExeptionName);
        }
        catch (err) {
            console.error('[MYSQL] getSubscribeNameByUser error:', String(err.message || ''));
            return '';
        }
    }
    async getSubscribeYearOfBirth(user) {
        const key = String(user || '').trim();
        if (!key)
            return '';
        await this.ensureSubscribeTable();
        try {
            const [rows] = await this.pool.query('SELECT `YearOfBirth` FROM `Subscribe` WHERE `User` = ? LIMIT 1', [key]);
            if (!rows || rows.length === 0)
                return '';
            const yearOfBirth = String(rows[0].YearOfBirth || '').trim();
            return yearOfBirth;
        }
        catch (err) {
            console.error('[MYSQL] getSubscribeYearOfBirth error:', String(err.message || ''));
            return '';
        }
    }
    async getContacts(requestingUser) {
        await this.ensureSubscribeTable();
        try {
            if (requestingUser) {
                const normalized = String(requestingUser).trim();
                // Check if requesting user is allowed: status === '1' or exceptionStatus === '1'
                const [userRows] = await this.pool.query('SELECT `Staus`, `ExeptionStatus`, `ExeptionName` FROM `Subscribe` WHERE `User` = ?', [normalized]);
                if (!userRows || userRows.length === 0) {
                    return [];
                }
                const userRow = userRows[0];
                const status = toTrimmedString(userRow.Staus);
                const exceptionStatus = toTrimmedString(userRow.ExeptionStatus);
                // If restricted user (status = 0 and exceptionStatus != 1), show all active secretaries
                const isRestricted = status === '0' && (exceptionStatus === '' || exceptionStatus === '0')
                    && (await this.findRestrictedUsers([normalized])).size > 0;
                if (isRestricted) {
                    const activeSecs = await this.listActiveSecretaries();
                    if (activeSecs && activeSecs.length > 0) {
                        return activeSecs.map(sec => ({
                            username: sec.PhoneNumber,
                            displayName: `מזכירות ${sec.DepartName}`,
                            fullName: `מזכירות ${sec.DepartName}`,
                            upic: '',
                            status: 1
                        }));
                    }
                    return []; // No secretary available
                }
                const isUnrestrictedSecretary = status === '0' && (exceptionStatus === '' || exceptionStatus === '0');
                if (status !== '1' && exceptionStatus !== '1' && !isUnrestrictedSecretary) {
                    return [];
                }
            }
            // Fetch all contacts from DB
            const [rows] = await this.pool.query('SELECT `User`, `FullName`, `Staus`, `ExeptionStatus`, `ExeptionName`, `Upic` FROM `Subscribe`');
            const users = [];
            rows.forEach((row) => {
                const user = String(row.User || '').trim();
                if (!user || user === 'undefined')
                    return;
                const nameColF = String(row.FullName || '').trim();
                const statusColG = toTrimmedString(row.Staus);
                const exceptionStatusColH = toTrimmedString(row.ExeptionStatus);
                const nameColI = String(row.ExeptionName || '').trim();
                const upic = String(row.Upic || '').trim();
                const finalName = nameColF !== '' ? nameColF : nameColI;
                const normalizedStatus = (statusColG === '1' || exceptionStatusColH === '1') ? 1 : 0;
                users.push({
                    username: user,
                    displayName: finalName !== '' ? finalName : user,
                    fullName: finalName,
                    exceptionName: nameColI,
                    upic: upic,
                    status: normalizedStatus
                });
            });
            // Sort alphabetically by displayName case-insensitively
            users.sort((a, b) => a.displayName.toLowerCase().localeCompare(b.displayName.toLowerCase()));
            return users;
        }
        catch (err) {
            const message = String(err.message || '');
            console.error('[MYSQL] getContacts error:', message);
            return [];
        }
    }
    async ensureSecretariesTable() {
        if (this.secretariesTableReady)
            return;
        try {
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`Secretaries\` (
          \`ID\` INT AUTO_INCREMENT PRIMARY KEY,
          \`DepartName\` VARCHAR(255) NOT NULL,
          \`PhoneNumber\` VARCHAR(100) NOT NULL,
          \`Status\` TINYINT DEFAULT 1
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            this.secretariesTableReady = true;
            console.log('[MYSQL] Secretaries table ensured.');
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureSecretariesTable warning:', message);
        }
    }
    async ensureBotSessionsTable() {
        if (this.botSessionsTableReady)
            return;
        try {
            await this.pool.execute(`
        CREATE TABLE IF NOT EXISTS \`BotSessions\` (
          \`UserPhone\` VARCHAR(100) PRIMARY KEY,
          \`Step\` VARCHAR(50) NOT NULL DEFAULT 'ID',
          \`CollectedData\` LONGTEXT NULL,
          \`UpdatedAt\` DATETIME DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
      `);
            this.botSessionsTableReady = true;
            console.log('[MYSQL] BotSessions table ensured.');
        }
        catch (err) {
            const message = String(err.message || '');
            console.warn('[MYSQL] ensureBotSessionsTable warning:', message);
        }
    }
    async addSecretary(departName, phoneNumber, status) {
        await this.ensureSecretariesTable();
        try {
            await this.pool.execute('INSERT INTO `Secretaries` (`DepartName`, `PhoneNumber`, `Status`) VALUES (?, ?, ?)', [departName.trim(), phoneNumber.trim(), status]);
            return true;
        }
        catch (err) {
            console.error('[MYSQL] addSecretary error:', err);
            return false;
        }
    }
    async editSecretary(id, departName, phoneNumber, status) {
        await this.ensureSecretariesTable();
        try {
            await this.pool.execute('UPDATE `Secretaries` SET `DepartName` = ?, `PhoneNumber` = ?, `Status` = ? WHERE `ID` = ?', [departName.trim(), phoneNumber.trim(), status, id]);
            return true;
        }
        catch (err) {
            console.error('[MYSQL] editSecretary error:', err);
            return false;
        }
    }
    async deleteSecretary(id) {
        await this.ensureSecretariesTable();
        try {
            await this.pool.execute('DELETE FROM `Secretaries` WHERE `ID` = ?', [id]);
            return true;
        }
        catch (err) {
            console.error('[MYSQL] deleteSecretary error:', err);
            return false;
        }
    }
    async listSecretaries() {
        await this.ensureSecretariesTable();
        try {
            const [rows] = await this.pool.query('SELECT * FROM `Secretaries` ORDER BY `DepartName` ASC');
            return rows;
        }
        catch (err) {
            console.error('[MYSQL] listSecretaries error:', err);
            return [];
        }
    }
    async listActiveSecretaries() {
        await this.ensureSecretariesTable();
        try {
            const [rows] = await this.pool.query('SELECT * FROM `Secretaries` WHERE `Status` = 1');
            return rows;
        }
        catch (err) {
            console.error('[MYSQL] listActiveSecretaries error:', err);
            return [];
        }
    }
    /**
     * Returns the subset of `users` limited to secretary chat: directory status 0,
     * no exception, and not an active secretary. Throws if subscriber statuses
     * cannot be read. If only `Secretaries` cannot be read, nobody is exempted:
     * users stay restricted but can still sign in.
     */
    async findRestrictedUsers(users) {
        const candidates = Array.from(new Set(users.map((u) => toTrimmedString(u)).filter(Boolean)));
        if (!candidates.length)
            return new Set();
        await this.ensureSubscribeTable();
        const [rows] = await this.pool.query('SELECT `User`, `Staus`, `ExeptionStatus` FROM `Subscribe` WHERE `User` IN (?)', [candidates]);
        const restricted = new Set((rows || [])
            .filter((row) => {
            const exceptionStatus = toTrimmedString(row.ExeptionStatus);
            return toTrimmedString(row.Staus) === '0' && (exceptionStatus === '' || exceptionStatus === '0');
        })
            .map((row) => toTrimmedString(row.User).toLowerCase()));
        if (!restricted.size)
            return new Set();
        await this.ensureSecretariesTable();
        let secretaries = [];
        try {
            [secretaries] = await this.pool.query('SELECT `PhoneNumber` FROM `Secretaries` WHERE `Status` = 1');
        }
        catch (err) {
            console.error('[MYSQL] findRestrictedUsers Secretaries error:', err.message);
        }
        const secretaryPhones = new Set((secretaries || []).map((row) => normalizePhone(row.PhoneNumber)));
        return new Set(candidates.filter((user) => restricted.has(user.toLowerCase()) && !secretaryPhones.has(normalizePhone(user))));
    }
    async getSecretaryByDepartment(departName) {
        await this.ensureSecretariesTable();
        try {
            const [rows] = await this.pool.query('SELECT * FROM `Secretaries` WHERE `DepartName` = ? AND `Status` = 1 LIMIT 1', [departName.trim()]);
            if (rows && rows.length > 0) {
                return rows[0];
            }
            return null;
        }
        catch (err) {
            console.error('[MYSQL] getSecretaryByDepartment error:', err);
            return null;
        }
    }
    async getBotSession(userPhone) {
        await this.ensureBotSessionsTable();
        try {
            const [rows] = await this.pool.query('SELECT * FROM `BotSessions` WHERE `UserPhone` = ? LIMIT 1', [userPhone.trim()]);
            if (rows && rows.length > 0) {
                const row = rows[0];
                let collectedData = {};
                if (row.CollectedData) {
                    try {
                        collectedData = JSON.parse(row.CollectedData);
                    }
                    catch {
                        collectedData = {};
                    }
                }
                return {
                    userPhone: row.UserPhone,
                    step: row.Step,
                    collectedData
                };
            }
            return null;
        }
        catch (err) {
            console.error('[MYSQL] getBotSession error:', err);
            return null;
        }
    }
    async saveBotSession(userPhone, step, collectedData) {
        await this.ensureBotSessionsTable();
        try {
            const serialized = JSON.stringify(collectedData || {});
            await this.pool.execute(`INSERT INTO \`BotSessions\` (\`UserPhone\`, \`Step\`, \`CollectedData\`)
         VALUES (?, ?, ?)
         ON DUPLICATE KEY UPDATE \`Step\` = VALUES(\`Step\`), \`CollectedData\` = VALUES(\`CollectedData\`)`, [userPhone.trim(), step.trim(), serialized]);
            return true;
        }
        catch (err) {
            console.error('[MYSQL] saveBotSession error:', err);
            return false;
        }
    }
    async deleteBotSession(userPhone) {
        await this.ensureBotSessionsTable();
        try {
            await this.pool.execute('DELETE FROM `BotSessions` WHERE `UserPhone` = ?', [userPhone.trim()]);
            return true;
        }
        catch (err) {
            console.error('[MYSQL] deleteBotSession error:', err);
            return false;
        }
    }
}
exports.MysqlLogsService = MysqlLogsService;
function createMysqlLogsServiceFromEnv(env = process.env) {
    const host = toTrimmedString(env.LOGS_DB_HOST || env.MYSQL_HOST || env.DB_HOST || '127.0.0.1');
    const port = toPositiveInteger(env.LOGS_DB_PORT || env.MYSQL_PORT || env.DB_PORT, 3306);
    const user = toTrimmedString(env.LOGS_DB_USER || env.MYSQL_USER || env.DB_USER || 'jmassalh_subscribes');
    const password = toTrimmedString(env.LOGS_DB_PASSWORD || env.MYSQL_PASSWORD || env.DB_PASSWORD);
    if (!password) {
        throw new Error('LOGS_DB_PASSWORD (or MYSQL_PASSWORD/DB_PASSWORD) must be configured; refusing to start without a database password');
    }
    const database = toTrimmedString(env.LOGS_DB_NAME || env.MYSQL_DATABASE || env.DB_NAME || 'jmassalh_subscribes');
    const table = normalizeTableName(env.LOGS_DB_TABLE || env.MYSQL_LOGS_TABLE || 'Logs');
    const connectionLimit = Math.max(1, Math.min(toPositiveInteger(env.LOGS_DB_CONNECTION_LIMIT || env.MYSQL_CONNECTION_LIMIT, 5), 30));
    return new MysqlLogsService({
        host,
        port,
        user,
        password,
        database,
        table,
        connectionLimit
    });
}
