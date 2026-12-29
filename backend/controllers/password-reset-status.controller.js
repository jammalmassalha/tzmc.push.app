function createPasswordResetStatusHandler(passwordResetService) {
    return async (req, res) => {
        try {
            const user = req.resolvedUser;
            if (!user) {
                return res.status(401).json({ error: 'Unauthorized' });
            }

            const requestId = (req.body && req.body.requestId) || (req.query && req.query.requestId);
            const request = await passwordResetService.getLatestSubmittedRequest(user, requestId);
            if (!request) {
                return res.json({ response: null, message: 'No active password reset request' });
            }

            let response = null;
            if (request.windows_update_status === 'SUCCESS') {
                response = 'הסיסמה אופסה בהצלחה. ניתן להתחבר עם הסיסמה החדשה.';
            } else if (request.windows_update_status === 'FAILED' ||
                (!request.windows_update_status && request.status === 'FAILED')) {
                response = 'אירעה שגיאה באיפוס הסיסמה. אנא פנה למחלקת מחשוב.';
            }

            return res.json({
                response,
                requestId: request.id,
                status: request.status,
                windowsStatus: request.windows_update_status,
                databaseEntry: {
                    id: request.id,
                    status: request.status,
                    createdAt: request.created_at,
                    completedAt: request.password_set_at
                }
            });
        } catch (error) {
            console.error('[RESET-PASSWORD/STATUS]', error);
            return res.status(500).json({ error: 'Failed to retrieve password reset status' });
        }
    };
}

module.exports = { createPasswordResetStatusHandler };
