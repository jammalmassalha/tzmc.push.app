const MESSAGE = 'איפוס סיסמה לפי שם משתמש אינו זמין כרגע. אנא נסה שוב מאוחר יותר.';

function disableUsernameReset(req, res) {
    return res.status(503).json({ error: MESSAGE });
}

module.exports = { disableUsernameReset };
