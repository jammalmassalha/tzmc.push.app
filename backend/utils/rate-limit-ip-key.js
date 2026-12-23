const { ipKeyGenerator } = require('express-rate-limit');

function getRateLimitIpKey(req) {
    const ip = String(req && (
        req.ip ||
        (req.socket && req.socket.remoteAddress)
    ) || '').trim();
    return ip ? ipKeyGenerator(ip) : 'unknown';
}

module.exports = { getRateLimitIpKey };
