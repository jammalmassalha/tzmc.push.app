const test = require('node:test');
const assert = require('node:assert/strict');

const {
  createItHelpdeskAgentController,
  __test__: {
    hasItDepartmentAccess,
    redactPersonalData,
    rankSources,
  },
} = require('../controllers/it-helpdesk-agent.controller');

test('IT agent access is limited to admins and users assigned to IT', () => {
  assert.equal(hasItDepartmentAccess({ role: 'Admin', departments: [] }), true);
  assert.equal(
    hasItDepartmentAccess({ role: 'Editor', departments: ['מערכות מידע'] }),
    true,
  );
  assert.equal(
    hasItDepartmentAccess({ role: 'Viewer', departments: ['מערכות מידע'] }),
    true,
  );
  assert.equal(
    hasItDepartmentAccess({ role: 'Editor', departments: ['אחזקה'] }),
    false,
  );
  assert.equal(hasItDepartmentAccess(null), false);
});

test('IT agent retrieval ranks title matches and excludes unrelated sources', () => {
  const sources = [
    { type: 'ticket', id: 1, title: 'Printer offline', text: 'Paper jam' },
    { type: 'document', name: 'VPN guide', title: 'VPN guide', text: 'Remote login' },
    { type: 'ticket', id: 2, title: 'Other issue', text: 'Printer offline steps' },
  ];

  assert.deepEqual(
    rankSources('printer offline', sources).map((source) => source.id ?? source.name),
    [1, 2],
  );
});

test('IT agent redacts email addresses and phone numbers before AI processing', () => {
  assert.equal(
    redactPersonalData('Contact staff@example.com or 050-123-4567'),
    'Contact [email] or [phone]',
  );
});

test('IT agent endpoint denies users outside IT before querying the AI service', async () => {
  const routes = new Map();
  const app = {
    post(paths, ...handlers) {
      for (const route of paths) routes.set(route, handlers);
    },
  };
  const controller = createItHelpdeskAgentController({
    pool: { query: async () => { throw new Error('unexpected database query'); } },
    getTablesReady: async () => {},
    getHelpdeskUserRole: async () => ({ role: 'Editor', departments: ['אחזקה'] }),
    env: { GEMINI_API_KEY: 'test-key' },
  });
  controller.registerRoutes(app, (_req, _res, next) => next(), (_req, _res, next) => next());

  const handlers = routes.get('/helpdesk/it-agent/ask');
  const response = {
    statusCode: 200,
    status(code) {
      this.statusCode = code;
      return this;
    },
    json(body) {
      this.body = body;
      return this;
    },
  };
  await handlers[2](
    { resolvedUser: 'staff', body: { question: 'Printer is offline' } },
    response,
  );

  assert.equal(response.statusCode, 403);
  assert.equal(response.body.result, 'error');
});
