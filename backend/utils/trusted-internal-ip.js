'use strict';

function parseTrustedInternalIps(value) {
    return new Set(
        String(value || '')
            .split(',')
            .map((ip) => ip.trim())
            .filter(Boolean)
    );
}

// req.ip honours the app's trust-proxy setting, so behind a local reverse proxy
// it is the real client address. A direct connection falls back to the socket.
function getSocketRemoteIp(req) {
    const address = (req && req.ip) || (req && req.socket && req.socket.remoteAddress) || '';
    return String(address).replace(/^::ffff:/, '');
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
