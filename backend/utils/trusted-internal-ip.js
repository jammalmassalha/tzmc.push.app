'use strict';

function parseTrustedInternalIps(value) {
    return new Set(
        String(value || '')
            .split(',')
            .map((ip) => ip.trim())
            .filter(Boolean)
    );
}

// Uses the socket address rather than X-Forwarded-For, which clients can spoof.
function getSocketRemoteIp(req) {
    return String((req && req.socket && req.socket.remoteAddress) || '').replace(/^::ffff:/, '');
}

function createTrustedOrAuthorizedMiddleware(requireAuthorizedUser, trustedIps, options = {}) {
    const candidateKeys = Array.isArray(options.candidateKeys) && options.candidateKeys.length
        ? options.candidateKeys
        : ['user'];
    const authorize = requireAuthorizedUser(options);

    return (req, res, next) => {
        if (!trustedIps.has(getSocketRemoteIp(req))) {
            console.warn(`[TRUSTED-IP] untrusted caller ${getSocketRemoteIp(req)} ${req.method} ${req.originalUrl}`);
            return authorize(req, res, next);
        }
        const sources = [req.query, req.params, req.body];
        for (const key of candidateKeys) {
            for (const source of sources) {
                const value = source && typeof source === 'object' ? source[key] : undefined;
                if (value !== undefined && value !== null && String(value).trim()) {
                    req.resolvedUser = String(value).trim().toLowerCase();
                    return next();
                }
            }
        }
        req.resolvedUser = '';
        return next();
    };
}

module.exports = {
    parseTrustedInternalIps,
    getSocketRemoteIp,
    createTrustedOrAuthorizedMiddleware,
};
