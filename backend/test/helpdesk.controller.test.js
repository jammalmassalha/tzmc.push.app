const test = require('node:test');
const assert = require('node:assert/strict');

const {
  __test__: {
    getHelpdeskRoleDepartments,
    canViewDepartmentTickets,
    canManageDepartmentTickets,
    normalizeHelpdeskUserStatus,
    ensureHelpdeskUserDepartmentsTable,
    getTicketStatusesByDepartmentIds,
    normalizeHelpdeskStatusKey,
    normalizeHelpdeskTicketStatuses,
    getDefaultTicketStatusKey,
    isTerminalTicketStatus,
  },
} = require('../controllers/helpdesk.controller');

test('helpdesk user status normalization handles database and legacy status values', () => {
  assert.equal(normalizeHelpdeskUserStatus('Active'), 'Active');
  assert.equal(normalizeHelpdeskUserStatus('פעיל'), 'Active');
  assert.equal(normalizeHelpdeskUserStatus(1), 'Active');
  assert.equal(normalizeHelpdeskUserStatus(false), 'Inactive');
  assert.equal(normalizeHelpdeskUserStatus('0'), 'Inactive');
  assert.equal(normalizeHelpdeskUserStatus(null), 'Active');
});

test('ticket status lookup falls back to built-in statuses when its table is missing', async () => {
  const statusesByDepartment = await getTicketStatusesByDepartmentIds(
    {
      query: async () => {
        const error = new Error("Table 'helpdesk_tickets_statuses' doesn't exist");
        error.errno = 1146;
        throw error;
      },
    },
    [7, 9],
  );

  assert.equal(statusesByDepartment.get(7)[0].key, 'open');
  assert.equal(statusesByDepartment.get(7).length, 4);
  assert.equal(statusesByDepartment.get(9)[0].key, 'open');
  assert.notEqual(statusesByDepartment.get(7), statusesByDepartment.get(9));
});

test('user update dependency ensures the multi-department table exists', async () => {
  let executedSql = '';
  await ensureHelpdeskUserDepartmentsTable({
    execute: async (sql) => {
      executedSql = sql;
    },
  });

  assert.match(executedSql, /CREATE TABLE IF NOT EXISTS `helpdesk_user_departments`/);
  assert.match(executedSql, /REFERENCES `helpdesk_users` \(`id`\)/);
});

test('helpdesk department helpers resolve multi-department membership', () => {
  assert.deepEqual(
    getHelpdeskRoleDepartments({
      role: 'Editor',
      department: 'Legacy',
      departments: [' מערכות מידע ', '', 'אחזקה'],
    }),
    ['מערכות מידע', 'אחזקה'],
  );

  assert.deepEqual(
    getHelpdeskRoleDepartments({
      role: 'Editor',
      department: 'מערכות מידע',
      departments: [],
    }),
    ['מערכות מידע'],
  );
});

test('helpdesk department helpers enforce view/manage role rules', () => {
  const admin = { role: 'Admin', department: '', departments: [] };
  const editor = { role: 'Editor', department: '', departments: ['מערכות מידע'] };
  const viewer = { role: 'Viewer', department: '', departments: ['מערכות מידע'] };

  assert.equal(canViewDepartmentTickets(admin, 'מחסן'), true);
  assert.equal(canManageDepartmentTickets(admin, 'מחסן'), true);

  assert.equal(canViewDepartmentTickets(editor, 'מערכות מידע'), true);
  assert.equal(canManageDepartmentTickets(editor, 'מערכות מידע'), true);
  assert.equal(canViewDepartmentTickets(editor, 'מחסן'), false);
  assert.equal(canManageDepartmentTickets(editor, 'מחסן'), false);

  assert.equal(canViewDepartmentTickets(viewer, 'מערכות מידע'), true);
  assert.equal(canManageDepartmentTickets(viewer, 'מערכות מידע'), false);
});

test('helpdesk status helpers normalize and resolve dynamic statuses', () => {
  assert.equal(
    normalizeHelpdeskStatusKey(' Awaiting Parts '),
    'awaiting_parts',
  );

  const statuses = normalizeHelpdeskTicketStatuses([
    {
      key: 'awaiting_parts',
      label: 'ממתין לחלקים',
      colorHex: '#123456',
      sortOrder: 3,
      isTerminal: false,
      isDefault: false,
    },
    {
      key: 'new_ticket',
      label: 'חדש',
      colorHex: '#654321',
      sortOrder: 0,
      isTerminal: false,
      isDefault: true,
    },
    {
      key: 'done',
      label: 'טופל',
      colorHex: '#ABCDEF',
      sortOrder: 4,
      isTerminal: true,
      isDefault: false,
    },
  ]);

  assert.equal(getDefaultTicketStatusKey(statuses), 'new_ticket');
  assert.equal(isTerminalTicketStatus(statuses, 'done'), true);
  assert.equal(isTerminalTicketStatus(statuses, 'awaiting_parts'), false);
});
