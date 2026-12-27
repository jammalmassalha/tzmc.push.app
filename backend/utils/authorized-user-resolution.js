function resolveAuthorizedUser(req, candidateUser, _options = {}, normalizeUserCandidate = (value) => String(value || '').trim()) {
    const sessionUser = normalizeUserCandidate(req && req.authUser);
    const requestedUser = normalizeUserCandidate(candidateUser);

    if (!sessionUser) {
        return {
            user: '',
            error: 'Authentication required',
            status: 401
        };
    }

    if (requestedUser && requestedUser !== sessionUser) {
        return {
            user: '',
            error: 'User mismatch',
            status: 403
        };
    }

    return { user: sessionUser, error: '', status: 200 };
}

module.exports = { resolveAuthorizedUser };
