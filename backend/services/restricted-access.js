'use strict';

// Server-side rules for users outside the company directory: they may only
// exchange direct messages with active secretaries.

const RESTRICTED_MESSAGE = 'Only chat with an active secretary is available';

// Deny by default: anything not listed here is closed to restricted users.
const ALLOWED_PATHS = new Set([
    '/version', '/app/update', '/register-device', '/reset-badge', '/log', '/verify-status',
    '/subscribe/sync', '/contacts', '/groups', '/messages', '/messages/sync', '/api/v1/chat/sync',
    '/messages/logs', '/messages/received', '/messages/received-batch', '/messages/ack-delivery',
    '/api/v1/messages/ack-delivery', '/stream', '/reply', '/upload', '/typing', '/reaction',
    '/read', '/delivered', '/mark-seen'
]);
const ALLOWED_PREFIXES = ['/auth/', '/flutter/', '/contacts/', '/uploads/', '/fluttertest'];
const STATIC_FILE = /\.(html|js|mjs|css|json|map|png|jpe?g|gif|svg|webp|ico|wasm|ttf|otf|woff2?|bin|symbols|webmanifest)$/;
const HISTORY_PATHS = new Set(['/messages', '/messages/sync', '/api/v1/chat/sync', '/messages/logs']);
const INTERACTION_PATHS = new Set(['/typing', '/reaction', '/read', '/delivered', '/mark-seen']);

function toList(value) {
    if (Array.isArray(value)) return value.flatMap(toList);
    return String(value || '').split(',').map((entry) => entry.trim()).filter(Boolean);
}

function userKey(value) {
    const text = String(value || '').trim().toLowerCase();
    if (!/^\+?[\d\s\-()]+$/.test(text)) return text;
    const digits = text.replace(/\D/g, '');
    return digits.startsWith('0') ? digits : `0${digits}`;
}

function normalizePath(value) {
    const path = String(value || '').toLowerCase().replace(/\/+$/, '');
    return path.replace(/^\/notify(?=\/|$)/, '');
}

function forbidden(message = RESTRICTED_MESSAGE) {
    const error = new Error(message);
    error.status = 403;
    return error;
}

function createRestrictedAccess({ mysqlLogsService }) {
    async function isRestricted(user) {
        return (await mysqlLogsService.findRestrictedUsers([user])).size > 0;
    }

    async function activeSecretaries() {
        const rows = await mysqlLogsService.listActiveSecretaries();
        return new Map((rows || []).map((row) => [userKey(row.PhoneNumber), row]));
    }

    async function requireSecretaryTarget(targets, groupId) {
        const secretaries = await activeSecretaries();
        const keys = Array.from(new Set(toList(targets).map(userKey)));
        if (groupId || keys.length !== 1 || !secretaries.has(keys[0])) {
            throw forbidden();
        }
        return secretaries.get(keys[0]);
    }

    // Throws 403 when a restricted user targets anything but one active secretary.
    async function assertInteraction(user, kind, payload = {}) {
        if (!(await isRestricted(user))) return;
        const targets = {
            typing: payload.targetUser || payload.originalSender || payload.chatId ||
                payload.recipient || payload.recipients,
            reaction: payload.targetUser || payload.originalSender,
            read: payload.sender || payload.from_user,
            delivered: payload.sender || payload.from_user,
            'mark-seen': payload.chatId
        }[kind];
        await requireSecretaryTarget(targets, payload.groupId);
    }

    // Returns the secretary a restricted sender is writing to, or null if unrestricted.
    async function resolveReplySecretary(user, { originalSender, membersToNotify, groupId } = {}) {
        if (!(await isRestricted(user))) return null;
        return requireSecretaryTarget([originalSender, membersToNotify], groupId);
    }

    // Drops restricted recipients unless the content is theirs or from a secretary.
    async function filterDeliverable(recipients, sender) {
        const list = toList(recipients);
        const senderKey = userKey(sender);
        if (!list.length || !senderKey) return list;
        const restricted = await mysqlLogsService.findRestrictedUsers(list);
        if (!restricted.size || (await activeSecretaries()).has(senderKey)) return list;
        return list.filter((entry) => !restricted.has(entry) || userKey(entry) === senderKey);
    }

    function filterHistory(user, body, secretaries) {
        const self = userKey(user);
        const isVisible = (message) => {
            if (!message || message.groupId || message.isGroup) return false;
            const sender = userKey(message.sender || message.reactor);
            if (secretaries.has(sender)) return true;
            if (sender && sender !== self) return false;
            return secretaries.has(userKey(message.toUser || message.chatId));
        };
        const isVisibleChat = (chat) => Boolean(chat && !chat.isGroup && secretaries.has(userKey(chat.chatId)));
        const filtered = { ...body };
        ['messages', 'newMessages'].forEach((key) => {
            if (Array.isArray(filtered[key])) filtered[key] = filtered[key].filter(isVisible);
        });
        ['chats', 'updatedChats'].forEach((key) => {
            if (Array.isArray(filtered[key])) filtered[key] = filtered[key].filter(isVisibleChat);
        });
        return filtered;
    }

    async function gate(req, res, next) {
        const user = req.authUser;
        if (!user) return next();
        const path = normalizePath(req.path);
        const isRead = req.method === 'GET' || req.method === 'HEAD';
        if (isRead && (path === '' || STATIC_FILE.test(path))) return next();
        try {
            if (!(await isRestricted(user))) return next();
            const allowed = ALLOWED_PATHS.has(path) ||
                ALLOWED_PREFIXES.some((prefix) => path.startsWith(prefix));
            if (!allowed) throw forbidden();
            if (path === '/groups') return res.json({ groups: [] });
            if (INTERACTION_PATHS.has(path)) {
                await assertInteraction(user, path.slice(1), req.body || {});
            }
            if (HISTORY_PATHS.has(path)) {
                const secretaries = await activeSecretaries();
                const sendJson = res.json.bind(res);
                res.json = (body) => sendJson(filterHistory(user, body, secretaries));
            }
            return next();
        } catch (error) {
            if (error && error.status === 403) {
                return res.status(403).json({ status: 'error', error: error.message, message: error.message });
            }
            console.error('[RESTRICTED ACCESS] Check failed:', error && error.message ? error.message : error);
            return res.status(503).json({ status: 'error', error: 'Access check unavailable' });
        }
    }

    return { assertInteraction, resolveReplySecretary, filterDeliverable, gate, isRestricted };
}

module.exports = { createRestrictedAccess };
