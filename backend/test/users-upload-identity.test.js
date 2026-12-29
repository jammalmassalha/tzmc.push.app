const test = require('node:test');
const assert = require('node:assert/strict');
const express = require('express');
const multer = require('multer');

const { extractUsersUploadIdentityCandidatesFromFiles, resolveUsersUploadIdentity } = require('../utils/users-upload-identity');
const { createTrustedOrAuthorizedMiddleware, parseTrustedInternalIps } = require('../utils/trusted-internal-ip');
const { createAuthorizedUserMiddleware } = require('../middleware/authorized-user.middleware');
const { resolveAuthorizedUser } = require('../utils/authorized-user-resolution');

test('extractUsersUploadIdentityCandidatesFromFiles returns filename stems for uploaded files', () => {
  const result = extractUsersUploadIdentityCandidatesFromFiles([
    { originalname: '0546799693.jpg', filename: '0546799693.jpg' },
    { originalname: 'runner.user.png', filename: 'runner.user.png' },
  ]);

  assert.deepEqual(result, ['0546799693', 'runner.user']);
});

test('extractUsersUploadIdentityCandidatesFromFiles ignores empty and invalid names', () => {
  const result = extractUsersUploadIdentityCandidatesFromFiles([
    { originalname: '', filename: '' },
    { originalname: '../avatar.jpg', filename: '..' },
    null,
  ]);

  assert.deepEqual(result, ['avatar']);
});

test('a trusted IP alone does not bypass the profile session check', () => {
  const authorize = createTrustedOrAuthorizedMiddleware(
    () => () => { throw new Error('unexpected session middleware'); },
    parseTrustedInternalIps('127.0.0.1'),
    { internalToken: 'test-token' },
  );
  const req = {
    socket: { remoteAddress: '127.0.0.1' },
    body: { user: 'alice' },
    resolveAuthorizedUserFromRequest: () => ({ error: 'Authentication required', status: 401 }),
  };
  authorize(req, {}, () => {});
  assert.equal(resolveUsersUploadIdentity(req, ['user'], String).status, 401);
});

test('multipart profile uploads authorize internal tokens without weakening session checks', async (t) => {
  const normalize = (value) => String(value || '').trim().toLowerCase();
  const { attachResolvedUser, requireAuthorizedUser } = createAuthorizedUserMiddleware({
    normalizeUserCandidate: normalize,
    resolveAuthorizedUser: (req, user, options) => resolveAuthorizedUser(req, user, options, normalize),
  });
  const app = express();
  app.use((req, _res, next) => {
    req.authUser = req.headers['x-test-user'];
    next();
  }, attachResolvedUser);
  app.post('/notify/upload/users',
    createTrustedOrAuthorizedMiddleware(requireAuthorizedUser, parseTrustedInternalIps(''), {
      internalToken: 'test-token',
      required: true,
    }),
    multer().single('file'),
    (req, res) => {
      const resolution = resolveUsersUploadIdentity(req, ['user'], normalize);
      res.status(resolution.status || 200).json(resolution);
    });

  const server = await new Promise((resolve) => {
    const listener = app.listen(0, '127.0.0.1', () => resolve(listener));
  });
  t.after(() => new Promise((resolve, reject) => server.close((err) => err ? reject(err) : resolve())));
  const url = `http://127.0.0.1:${server.address().port}/notify/upload/users`;
  async function send(user, headers = {}) {
    const form = new FormData();
    if (user !== null) form.append('user', user);
    form.append('file', new Blob(['image']), 'profile.jpg');
    const response = await fetch(url, { method: 'POST', headers, body: form });
    return { status: response.status, body: await response.json() };
  }

  assert.deepEqual(await send(' Alice ', { 'X-Internal-Token': 'test-token' }), {
    status: 200, body: { user: 'alice' },
  });
  assert.equal((await send(null, { 'X-Internal-Token': 'test-token' })).status, 400);
  assert.equal((await send('alice', { 'X-Internal-Token': 'incorrect' })).status, 401);
  assert.equal((await send('alice')).status, 401);
  assert.equal((await send('alice', { 'X-Test-User': 'alice' })).status, 200);
  assert.equal((await send('bob', { 'X-Test-User': 'alice' })).status, 403);
});
