const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const os = require('node:os');
const path = require('node:path');

const {
  createItHelpdeskAgentController,
  __test__: {
    hasItDepartmentAccess,
    redactPersonalData,
    rankSources,
    buildPrompt,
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

test('IT agent searches document text beyond the first context chunk', () => {
  const source = {
    type: 'document',
    name: 'network-guide.docx',
    title: 'network-guide.docx',
    text: `${'General setup instructions. '.repeat(200)}Printer offline restart steps`,
  };

  const [match] = rankSources('printer offline', [source]);
  assert.ok(match);
  assert.match(match.text, /Printer offline restart steps/);
  assert.ok(match.text.length <= 3500);
});

test('IT agent prompt includes visual knowledge filenames without claiming no data', () => {
  const prompt = buildPrompt('What is in this screenshot?', [], [
    { name: 'printer-error.png' },
  ]);
  assert.match(prompt, /printer-error\.png/);
  assert.doesNotMatch(prompt, /לא נמצאו מקורות רלוונטיים/);
});

test('IT agent redacts email addresses and phone numbers before AI processing', () => {
  assert.equal(
    redactPersonalData('Contact staff@example.com or 050-123-4567'),
    'Contact [email] or [phone]',
  );
});

test('IT agent extracts DOCX/PDF text and sends PNG files as visual context', async (t) => {
  const uploadsDir = await fs.mkdtemp(path.join(os.tmpdir(), 'it-agent-'));
  t.after(() => fs.rm(uploadsDir, { recursive: true, force: true }));
  const knowledgeDir = path.join(uploadsDir, 'IT-Helpdesk-Knowledge');
  await fs.mkdir(knowledgeDir);

  const mammothEntry = require.resolve('mammoth');
  const docxFixture = path.resolve(
    path.dirname(mammothEntry),
    '../test/test-data/single-paragraph.docx',
  );
  await fs.copyFile(docxFixture, path.join(knowledgeDir, 'network-guide.docx'));
  await fs.writeFile(
    path.join(knowledgeDir, 'printer-guide.pdf'),
    createTextPdf('Printer restart steps are in this PDF guide.'),
  );
  const png = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/p9sAAAAASUVORK5CYII=',
    'base64',
  );
  await fs.writeFile(path.join(knowledgeDir, 'printer-error.png'), png);

  const controller = createItHelpdeskAgentController({
    pool: {},
    getTablesReady: async () => {},
    getHelpdeskUserRole: async () => null,
    uploadDir: uploadsDir,
  });
  const knowledge = await controller.loadKnowledgeFiles();

  assert.ok(
    knowledge.sources.some((source) =>
      source.name === 'network-guide.docx' && source.text.trim().length > 0),
  );
  assert.ok(
    knowledge.sources.some((source) =>
      source.name === 'printer-guide.pdf' &&
      source.text.includes('Printer restart steps')),
  );
  assert.ok(
    rankSources('printer restart', knowledge.sources)
      .some((source) => source.name === 'printer-guide.pdf'),
  );
  assert.equal(knowledge.visualSources.length, 1);
  assert.equal(knowledge.visualSources[0].name, 'printer-error.png');
  assert.equal(knowledge.visualSources[0].inlineData.mimeType, 'image/png');
  assert.deepEqual(
    Buffer.from(knowledge.visualSources[0].inlineData.data, 'base64'),
    png,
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

function createTextPdf(text) {
  const stream = `BT /F1 14 Tf 20 80 Td (${text}) Tj ET`;
  const objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 144] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    `<< /Length ${Buffer.byteLength(stream)} >>\nstream\n${stream}\nendstream`,
  ];
  let pdf = '%PDF-1.4\n';
  const offsets = [0];
  for (let index = 0; index < objects.length; index += 1) {
    offsets.push(Buffer.byteLength(pdf));
    pdf += `${index + 1} 0 obj\n${objects[index]}\nendobj\n`;
  }
  const xrefOffset = Buffer.byteLength(pdf);
  pdf += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n`;
  for (const offset of offsets.slice(1)) {
    pdf += `${String(offset).padStart(10, '0')} 00000 n \n`;
  }
  pdf += `trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n`;
  pdf += `startxref\n${xrefOffset}\n%%EOF`;
  return Buffer.from(pdf);
}
