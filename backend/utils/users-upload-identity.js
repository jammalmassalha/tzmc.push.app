const path = require('path');
const { internalTokenAuthorized } = require('./trusted-internal-ip');

function normalizeCandidateName(rawValue) {
    const trimmed = String(rawValue || '')
        .replace(/[\u0000-\u001f\u007f]+/g, '')
        .trim();
    if (!trimmed) {
        return '';
    }
    const baseName = path.basename(trimmed);
    if (!baseName || baseName === '.' || baseName === '..') {
        return '';
    }
    const stem = String(path.parse(baseName).name || '').trim();
    if (!stem || stem === '.' || stem === '..') {
        return '';
    }
    return stem;
}

function extractUsersUploadIdentityCandidatesFromFiles(files) {
    const fileList = Array.isArray(files) ? files : [files];
    const candidates = new Set();
    fileList.forEach((file) => {
        if (!file || typeof file !== 'object') {
            return;
        }
        [file.originalname, file.filename].forEach((value) => {
            const candidate = normalizeCandidateName(value);
            if (candidate) {
                candidates.add(candidate);
            }
        });
    });
    return Array.from(candidates);
}

function resolveUsersUploadIdentity(req, candidateKeys, normalizeUserCandidate) {
    if (req[internalTokenAuthorized]) {
        const rawUser = req.body && req.body.user;
        const user = typeof rawUser === 'string' ? normalizeUserCandidate(rawUser) : '';
        return user
            ? { user }
            : { user: '', error: 'Missing user', status: 400 };
    }
    return typeof req.resolveAuthorizedUserFromRequest === 'function'
        ? req.resolveAuthorizedUserFromRequest({ required: true, candidateKeys })
        : { user: '', error: 'Missing user', status: 400 };
}

module.exports = {
    extractUsersUploadIdentityCandidatesFromFiles,
    resolveUsersUploadIdentity
};
