'use strict';

function parseAllowedOrigins(value) {
    return new Set(
        String(value || '')
            .split(',')
            .map((origin) => {
                try {
                    return new URL(origin.trim()).origin;
                } catch (_error) {
                    return '';
                }
            })
            .filter(Boolean),
    );
}

function isCorsOriginAllowed(origin, allowedOrigins, isAllowedHost) {
    if (!origin) return true;

    let parsedOrigin;
    try {
        parsedOrigin = new URL(origin);
    } catch (_error) {
        return false;
    }

    return allowedOrigins.has(parsedOrigin.origin) ||
        isAllowedHost(parsedOrigin.hostname);
}

module.exports = {
    parseAllowedOrigins,
    isCorsOriginAllowed,
};
