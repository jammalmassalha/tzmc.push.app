const { registerReadRoute } = require('../utils/read-route');
const {
  ShuttleShiftOptionsValidationError,
  getShuttleShiftOptions,
  replaceShuttleShiftOptions
} = require('../services/shuttle-shift-options.service');

function registerShuttleShiftOptionsRoutes(app, deps = {}) {
  const { dbPool, requireAuthorizedUser, adminUsers = new Set() } = deps;
  if (typeof requireAuthorizedUser !== 'function') {
    throw new Error('registerShuttleShiftOptionsRoutes requires requireAuthorizedUser');
  }

  const requireUser = requireAuthorizedUser({
    required: true,
    candidateKeys: ['user'],
    onError: (_req, res, resolution) => res.status(resolution.status || 401).json({
      result: 'error',
      message: resolution.error || 'Authentication required'
    })
  });

  const isAdmin = (req) => {
    const sessionUser = String(req.authUser || '').trim().toLowerCase();
    const resolvedUser = String(req.resolvedUser || '').trim().toLowerCase();
    return Boolean(sessionUser && sessionUser === resolvedUser && adminUsers.has(sessionUser));
  };
  const paths = ['/shuttle/shifts', '/notify/shuttle/shifts'];

  registerReadRoute(app, paths, requireUser, async (req, res) => {
    if (!dbPool) {
      return res.status(503).json({ result: 'error', message: 'Database service is not available' });
    }
    try {
      const options = await getShuttleShiftOptions(dbPool);
      return res.json({
        result: 'success',
        options,
        canManage: isAdmin(req)
      });
    } catch (error) {
      console.error('[ShuttleShiftOptions] Failed to load options:', error);
      return res.status(500).json({ result: 'error', message: 'Failed to load shuttle times' });
    }
  });

  app.put(paths, requireUser, async (req, res) => {
    if (!req.authUser) {
      return res.status(401).json({ result: 'error', message: 'Authentication required' });
    }
    if (!isAdmin(req)) {
      return res.status(403).json({ result: 'error', message: 'Administrator access required' });
    }
    if (!dbPool) {
      return res.status(503).json({ result: 'error', message: 'Database service is not available' });
    }

    try {
      const options = await replaceShuttleShiftOptions(dbPool, req.body?.times);
      return res.json({ result: 'success', options, canManage: true });
    } catch (error) {
      const status = error instanceof ShuttleShiftOptionsValidationError ? 400 : 500;
      if (status === 500) {
        console.error('[ShuttleShiftOptions] Failed to save options:', error);
      }
      return res.status(status).json({
        result: 'error',
        message: status === 400 ? error.message : 'Failed to save shuttle times'
      });
    }
  });
}

module.exports = { registerShuttleShiftOptionsRoutes };
