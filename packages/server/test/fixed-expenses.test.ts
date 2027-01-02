import { randomUUID } from 'node:crypto';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { RecurringService } from '../src/services/recurring-service.js';
import { FixedExpenseService } from '../src/services/fixed-expense-service.js';
import { PortabilityService } from '../src/services/portability-service.js';
import { AuthService } from '../src/services/auth-service.js';
import { MasterDataService } from '../src/services/master-data-service.js';

const accountId = 'builtin-default-account';
const categoryId = 'builtin-expense-other';
const at = (day: string) => Date.parse(day + 'T12:00:00+08:00');
const path = '/api/v1/recurring/fixed-expenses';
const base = { accountId, categoryId, type: 0, amountCents: 3000 };
let now: number;
let db: Db;
let app: FastifyInstance;
let session: string;
let expectedUserId: string;
let bills: TransactionService;
let rules: RecurringService;
const get = (url = path) => app.inject({ method: 'GET', url, headers: { cookie: session } });
const post = (payload: Record<string, unknown>) => app.inject({
  method: 'POST', url: path + '/actions', headers: { cookie: session, 'x-requested-with': 'fetch' }, payload,
});
const action = (action: string, fields = {}) => ({ operationId: randomUUID(), expectedUserId, action, ...fields });
const create = (day = '2026-10-08', fields = {}) => rules.createRule({
  ...base, name: '会员', frequency: 'monthly', anchorDate: at(day), ...fields,
});
async function book() {
  const response = await get();
  expect(response.statusCode).toBe(200);
  return response.json();
}
beforeEach(async () => {
  now = at('2026-10-08');
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  const clock = { now: () => now };
  bills = new TransactionService(db, clock);
  rules = new RecurringService(db, clock);
  const config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', JIZHANG_USERNAME: 'fixture-user',
    JIZHANG_PASSWORD_HASH: 'example-placeholder', DATA_DIR: './data' });
  const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, ...clock });
  await authService.setPassword('fixture-user', 'fixture-token');
  app = buildApp({ config, db, authService, secureCookies: false, ...clock });
  await loginAgain();
});
async function loginAgain() {
  const login = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: { 'x-requested-with': 'fetch' },
    payload: { username: 'fixture-user', password: 'fixture-token' } });
  const cookie = login.cookies[0]!;
  session = cookie.name + '=' + cookie.value;
  expectedUserId = (await get('/api/v1/transfers/capabilities')).json().userId;
}
afterEach(async () => { await app.close(); db.close(); });

const occurrence = (item: { id: string; updatedAt: number }) =>
  ({ occurrenceId: item.id, expectedUpdatedAt: item.updatedAt });
const options = async (id: string, offset = 0) => {
  const result = await get(path + '/candidates?occurrenceId=' + id + '&offset=' + offset);
  expect(result.statusCode).toBe(200);
  return result.json();
};

describe('fixed expenses', () => {
  it('reviews pending items by plan and linked originals by posting month and account, without generating or writing', async () => {
    const second = new MasterDataService(db, { now: () => now }).createAccount({
      name: '示例卡', type: 0, initialBalanceCents: 0,
    });
    const due = create('2026-10-01');
    create('2026-10-02', { accountId: second.id });
    create('2026-10-03');
    create('2026-10-04', { type: 1, categoryId: 'builtin-income-other' });
    rules.generateDue();
    const original = bills.create({ ...base, date: at('2026-09-30'), amountCents: 3250 });
    const item = rules.listPending().find(row => row.ruleId === due.id)!;
    const source = (await options(item.id)).items.find((row: { id: string }) => row.id === original.id);
    expect(source).toBeDefined();
    expect((await post(action('match', { ...occurrence(item), source }))).statusCode).toBe(201);
    create('2026-10-07'); // due, not yet generated
    const before = rules.listPending();
    const read = async (month: string, account?: string) => {
      const result = await get('/api/v1/stats/monthly-report?month=' + month + (account ? '&accountId=' + account : ''));
      expect(result.statusCode).toBe(200);
      return result.json();
    };
    const october = await read('2026-10');
    expect(october).toMatchObject({ activeDays: 0, summary: { expenseCents: 0 },
      fixedExpenses: { pendingCount: 2, postedCount: 0, missingCount: 0 } });
    expect((await read('2026-10', second.id)).fixedExpenses.pendingCount).toBe(1);
    const september = await read('2026-09', accountId);
    expect(september).toMatchObject({ budget: null, summary: { expenseCents: 3250 },
      fixedExpenses: { pendingCount: 0, postedCount: 1, missingCount: 0 } });
    expect((await read('2026-09', second.id)).fixedExpenses.postedCount).toBe(0);
    expect(rules.listPending()).toEqual(before);
    const entries = '/api/v1/ledger-entries?kind=fixedExpense&from=' + september.window.from + '&to=' + september.window.to;
    expect((await get(entries)).json()).toMatchObject({ items: [{ id: original.id }], total: 1, summary: { expenseCents: 3250 } });
    expect((await get(entries + '&accountId=' + second.id)).json().total).toBe(0);
    bills.softDelete(original.id);
    const changed = await read('2026-10');
    expect(changed.revision).not.toBe(october.revision);
    expect(changed.fixedExpenses).toEqual({ pendingCount: 2, postedCount: 0, missingCount: 1 });
    expect((await get(entries)).json().total).toBe(0);
    bills.restore(original.id);
    expect((await read('2026-10')).fixedExpenses).toEqual(october.fixedExpenses);
    expect((await get(entries)).json().total).toBe(1);
  });

  it('projects expenses only without generating, posting or consuming the monthly budget', async () => {
    const rent = create('2026-10-01', { frequency: 'weekly' });
    create('2026-10-08', { type: 1, categoryId: 'builtin-income-other' });
    expect(await book()).toMatchObject({ month: '2026-10', userId: expectedUserId,
      estimatedCents: 15000, actualCents: 0, budgetUsedCents: 0, occurrences: [],
      items: [{ id: rent.id, dueCount: 2, reminder: true, reminderDays: 3, estimatedCents: 15000 }] });
    expect(rules.listPending()).toEqual([]);
    expect(rules.getRule(rent.id)).toEqual(rent);
    expect((await post(action('generate'))).statusCode).toBe(201);
    expect(rules.listPending()).toHaveLength(2);
    expect(await book()).toMatchObject({ estimatedCents: 15000, actualCents: 0, budgetUsedCents: 0 });
    expect((await get('/api/v1/accounts/balances')).json().totalBalanceCents).toBe(0);
  });
  it('retains generated amounts, skips once, pauses, resumes without backfill and preserves history on cancellation', async () => {
    const rule = create('2026-10-01', { frequency: 'weekly' });
    rules.generateDue();
    const [first, second] = rules.listPending();
    rules.updateRule(rule.id, { amountCents: 5000 });
    expect(await book()).toMatchObject({ estimatedCents: 21000, actualCents: 0 });
    const skip = action('ignore', occurrence(first!));
    expect((await post(skip)).statusCode).toBe(201);
    expect((await post(skip)).statusCode).toBe(201);
    expect(await book()).toMatchObject({ estimatedCents: 18000, actualCents: 0 });
    const confirm = action('confirm', { ...occurrence(second!), expectedCandidateRevision: (await options(second!.id)).revision });
    const result = await post(confirm);
    expect(result.statusCode).toBe(201);
    expect((await post(confirm)).json()).toEqual(result.json());
    expect((await post(action('confirm', occurrence(second!)))).statusCode).toBe(409);
    expect(rules.confirmOccurrence(second!.id).created).toBe(false);
    rules.setRuleEnabled(rule.id, false);
    expect(await book()).toMatchObject({ estimatedCents: 3000, actualCents: 3000, budgetUsedCents: 3000,
      items: [{ reminder: false, nextDate: null, enabled: false }] });
    now = at('2026-10-16');
    rules.setRuleEnabled(rule.id, true);
    expect(await book()).toMatchObject({ estimatedCents: 13000, actualCents: 3000, items: [{ dueCount: 0 }] });
    now = at('2026-10-23');
    rules.generateDue();
    expect(rules.listPending()).toHaveLength(1);
    rules.deleteRule(rule.id);
    expect(await book()).toMatchObject({ items: [], estimatedCents: 3000, actualCents: 3000, budgetUsedCents: 3000 });
    expect(rules.listPending()).toEqual([]);
  });

  it('keeps the monthly anchor through a future skip, resume, leap February and a changed reminder', async () => {
    now = at('2028-02-26');
    await loginAgain();
    const rule = create('2028-01-31');
    rules.generateDue();
    const item = (await book()).items[0];
    const target = { ruleId: rule.id, expectedUpdatedAt: item.updatedAt };
    expect(item).toMatchObject({ estimatedCents: 3000, reminder: true, dueCount: 0 });
    const off = action('reminder', { ...target, expectedReminderDays: 3, reminderDays: null });
    expect((await post(off)).statusCode).toBe(201);
    expect((await post({ ...off, operationId: randomUUID() })).statusCode).toBe(409);
    expect((await book()).items[0]).toMatchObject({ reminder: false, reminderDays: null });
    const skip = action('skip', { ...target, plannedDate: item.nextDate });
    expect((await post(skip)).statusCode).toBe(201);
    expect((await post(skip)).statusCode).toBe(201);
    expect((await post({ ...skip, operationId: randomUUID() })).statusCode).toBe(409);
    rules.setRuleEnabled(rule.id, false);
    const resumed = rules.setRuleEnabled(rule.id, true);
    expect(new Date(resumed.nextDueDate).getDate()).toBe(31);
    expect(new Date(resumed.nextDueDate).getMonth()).toBe(2);
    expect(await book()).toMatchObject({ month: '2028-02', estimatedCents: 0 });
    now = at('2028-03-31');
    await loginAgain();
    expect((await post(action('reminder', { ruleId: rule.id, expectedUpdatedAt: resumed.updatedAt,
      reminderDays: 0, expectedReminderDays: null }))).statusCode).toBe(201);
    expect(await book()).toMatchObject({ estimatedCents: 3000, items: [{ dueCount: 1, reminder: true }] });
    expect(rules.generateDue().created).toBe(1);
  });

  it('matches a real CSV import once at its actual amount, including replay after a lost response', async () => {
    const csv = new PortabilityService(db, { dataDir: '.' });
    const original = bills.create({ ...base, date: now, amountCents: 3250, note: '本期会员' });
    const data = csv.exportTransactionsCsv();
    db.prepare('DELETE FROM transactions WHERE id=?').run(original.id);
    expect(csv.importTransactionsCsv(data).inserted).toBe(1);
    create();
    create();
    rules.generateDue();
    const [first, second] = rules.listPending();
    const source = (await options(first!.id)).items[0];
    expect(source).toMatchObject({ id: original.id, amountCents: 3250 });
    expect(await book()).toMatchObject({ estimatedCents: 6000, actualCents: 0, budgetUsedCents: 3250 });
    const match = action('match', { ...occurrence(first!), source });
    const result = await post(match);
    expect(result.statusCode).toBe(201);
    expect(result.json()).toEqual({ request: match, transactionId: original.id });
    expect((await post(match)).json()).toEqual(result.json());
    expect((await post({ ...match, ...occurrence(second!) })).statusCode).toBe(409);
    expect((await post({ ...match, ...occurrence(second!), operationId: randomUUID() })).statusCode).toBe(409);
    expect((await options(second!.id)).items).toEqual([]);
    expect((await get('/api/v1/financial-planning/operations/' + match.operationId)).json().response).toEqual(result.json());
    expect(rules.confirmOccurrence(first!.id)).toMatchObject({ created: false, transaction: { id: original.id } });
    expect(csv.importTransactionsCsv(data).inserted).toBe(0);
    expect(await book()).toMatchObject({ estimatedCents: 6000, actualCents: 3250, budgetUsedCents: 3250 });
    expect((await get('/api/v1/accounts/balances')).json().totalBalanceCents).toBe(-3250);
    expect((await get('/api/v1/ledger-entries')).json().total).toBe(1);
    const restored = new Database(db.serialize());
    try {
      initializeDatabase(restored, null);
      initializeDatabase(restored, null);
      const service = new FixedExpenseService(restored, expectedUserId, () => now);
      expect(service.list().actualCents).toBe(3250);
      expect(service.post(match)).toEqual(result.json());
    } finally { restored.close(); }
    bills.softDelete(original.id);
    expect(await book()).toMatchObject({ actualCents: 0, budgetUsedCents: 0 });
    bills.restore(original.id);
    expect((await book()).actualCents).toBe(3250);
  });

  it('excludes invalid candidates and rechecks the chosen facts, account and original pending version', async () => {
    const catalog = new MasterDataService(db, { now: () => now });
    const card = catalog.createAccount({ name: '示例卡', type: 0, initialBalanceCents: 0 });
    create('2026-10-08', { accountId: card.id });
    rules.generateDue();
    const item = rules.listPending()[0]!;
    const details = { ...base, accountId: card.id, date: now };
    bills.create({ ...base, date: now });
    bills.create({ ...details, type: 1, categoryId: 'builtin-income-other' });
    bills.create({ ...details, date: at('2026-10-04') });
    bills.create({ ...details, date: now + 1000 });
    bills.softDelete(bills.create(details).id);
    const bill = bills.create(details);
    const page = await options(item.id);
    expect(page.items).toHaveLength(1);
    const match = action('match', { ...occurrence(item), source: page.items[0] });
    expect((await post({ ...match, expectedUpdatedAt: item.updatedAt - 1 })).statusCode).toBe(409);
    bills.update(bill.id, { amountCents: 3200 });
    expect((await post(match)).statusCode).toBe(409);
    const source = (await options(item.id)).items[0];
    const disabled = catalog.setAccountDisabled(card.id, true, card.updatedAt);
    expect((await post({ ...match, source })).statusCode).toBe(409);
    expect((await book()).items[0]).toMatchObject({ disabled: true, reminder: false, nextDate: null });
    expect((await post(action('confirm', { ...occurrence(item), expectedCandidateRevision: page.revision }))).statusCode).toBe(400);
    catalog.setAccountDisabled(card.id, false, disabled.updatedAt);
    expect((await post({ ...match, source })).statusCode).toBe(409);
    expect((await post({ ...match, source: (await options(item.id)).items[0] })).statusCode).toBe(201);
  });

  it('separates the posting month from the expected month, including refunds and later edits', async () => {
    now = at('2026-11-01');
    create('2026-10-31');
    rules.generateDue();
    const item = rules.listPending()[0]!;
    const bill = bills.create({ ...base, date: now });
    bills.create({ ...base, date: now, type: 1, categoryId: 'builtin-income-refund',
      isRefund: true, refundLinkedTxIds: [bill.id] });
    const source = (await options(item.id)).items[0];
    expect((await post(action('match', { ...occurrence(item), source }))).statusCode).toBe(201);
    expect(await book()).toMatchObject({ month: '2026-11', estimatedCents: 3000, actualCents: 3000,
      budgetUsedCents: 3000, occurrences: [{ plannedDate: item.plannedDate, actualDate: now }] });
    bills.update(bill.id, { amountCents: 4000 });
    expect(await book()).toMatchObject({ estimatedCents: 3000, actualCents: 4000, budgetUsedCents: 4000 });
  });

  it('rejects a new posting if another device imported a candidate since review', async () => {
    create();
    rules.generateDue();
    const item = rules.listPending()[0]!;
    const before = await options(item.id);
    expect(before.items).toEqual([]);
    const input = action('confirm', { ...occurrence(item), expectedCandidateRevision: before.revision });
    bills.create({ ...base, date: now });
    const after = await options(item.id);
    expect(after.revision).not.toBe(before.revision);
    expect((await post(input)).statusCode).toBe(409);
    expect(rules.listPending()).toHaveLength(1);
    expect((await get('/api/v1/financial-planning/operations/' + input.operationId)).statusCode).toBe(404);
    expect((await get('/api/v1/ledger-entries')).json().total).toBe(1);
  });

  it('rolls back a posting when its receipt cannot be saved', async () => {
    create();
    rules.generateDue();
    const item = rules.listPending()[0]!;
    const input = action('confirm', { ...occurrence(item), expectedCandidateRevision: (await options(item.id)).revision });
    db.exec("CREATE TRIGGER fail_receipt BEFORE INSERT ON financial_operations BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    expect((await post(input)).statusCode).toBe(500);
    expect(rules.listPending()).toHaveLength(1);
    expect((await book()).budgetUsedCents).toBe(0);
    db.exec('DROP TRIGGER fail_receipt');
    expect((await post(input)).statusCode).toBe(201);
    expect((await book()).budgetUsedCents).toBe(3000);
  });

  it('bounds old daily schedules like the generator and rejects unsafe sums', async () => {
    const rule = create('2024-01-01', { frequency: 'daily' });
    expect(await book()).toMatchObject({ estimatedCents: 93000, items: [{ hasOlderDue: true, dueCount: 12 }] });
    expect(rules.generateDue()).toEqual({ created: 12, truncated: 1 });
    expect((await book()).estimatedCents).toBe(93000);
    rules.updateRule(rule.id, { amountCents: Number.MAX_SAFE_INTEGER });
    expect((await get()).statusCode).toBe(400);
  });

  it('paginates candidates and sorts exact amounts first', async () => {
    create();
    rules.generateDue();
    const item = rules.listPending()[0]!;
    for (let i = 0; i < 50; i++) bills.create({ ...base, amountCents: 4000, date: now });
    const exact = bills.create({ ...base, date: now - 1000 });
    const first = await options(item.id);
    const last = await options(item.id, 50);
    expect(first.items).toHaveLength(50);
    expect(first.items[0].id).toBe(exact.id);
    expect(first.hasMore).toBe(true);
    expect(last.hasMore).toBe(false);
    expect(last.revision).toBe(first.revision);
    expect(last.items).toHaveLength(1);
    expect(first.items).not.toContainEqual(last.items[0]);
  });

  it('requires authentication, CSRF, session identity and valid input', async () => {
    expect((await app.inject({ method: 'GET', url: path })).statusCode).toBe(401);
    expect((await app.inject({ method: 'GET', url: path + '/candidates' })).statusCode).toBe(401);
    expect((await app.inject({ method: 'POST', url: path + '/actions',
      headers: { 'x-requested-with': 'fetch' }, payload: {} })).statusCode).toBe(401);
    expect((await app.inject({ method: 'POST', url: path + '/actions',
      headers: { cookie: session }, payload: {} })).statusCode).toBe(403);
    expect((await post(action('generate', { expectedUserId: 'other' }))).statusCode).toBe(409);
    expect((await post(action('generate', { extra: 1 }))).statusCode).toBe(400);
    expect((await get(path + '?extra=1')).statusCode).toBe(400);
    expect((await get(path + '/candidates?occurrenceId=example&offset=-1')).statusCode).toBe(400);
    const rule = create();
    expect((await post(action('reminder', { ruleId: rule.id, expectedUpdatedAt: rule.updatedAt,
      expectedReminderDays: 3, reminderDays: 31 }))).statusCode).toBe(400);
  });
});
