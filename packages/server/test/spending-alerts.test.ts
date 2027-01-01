import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { AuthService } from '../src/services/auth-service.js';
import { MonthlyBudgetService } from '../src/services/monthly-budget-service.js';
import { PortabilityService } from '../src/services/portability-service.js';
import { SpendingAlertsService } from '../src/services/spending-alerts-service.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { TransferService } from '../src/services/transfer-service.js';

const path = '/api/v1/spending-alerts';
const month = '2026-12';
const start = Date.parse('2026-12-01T00:00:00+08:00');
const day = 86_400_000;
const now = () => start + 10 * day;
const accountId = 'builtin-default-account';
const categoryId = 'builtin-expense-food';
const base = { accountId, categoryId, type: 0 };
const defaults = { enabled: true, largeCents: 100_000, duplicateMinutes: 5, spikePercent: 200, budgetPercent: 80 };
const csrf = { 'x-requested-with': 'fetch' };
let db: Db;
let bills: TransactionService;
let budget: MonthlyBudgetService;
let app: FastifyInstance;
let cookie: string;
let expectedUserId: string;
function spend(amountCents: number, date = now(), fields = {}) {
  return bills.create({ ...base, date, amountCents, ...fields });
}
const get = (url = path) => app.inject({ url, headers: { cookie } });
async function list(suffix = '') {
  const response = await get(path + suffix);
  expect(response.statusCode, response.body).toBe(200);
  expect(response.headers['cache-control']).toContain('no-store');
  return response.json();
}
const put = (operation: string, fields: Record<string, unknown>) => app.inject({
  method: 'PUT', url: path + '/' + operation, headers: { cookie, ...csrf },
  payload: { expectedUserId, month, expectedRevision: 0, ...fields },
});
const ignore = (alertId: string, expectedRevision = 0) => put('ignore', { alertId, expectedRevision });
const configure = (changes: Record<string, unknown>, expectedRevision = 0) =>
  put('settings', { settings: { ...defaults, ...changes }, expectedRevision });

beforeEach(async () => {
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  bills = new TransactionService(db, { now });
  budget = new MonthlyBudgetService(db, { now });
  const config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', JIZHANG_USERNAME: 'fixture-user',
    JIZHANG_PASSWORD_HASH: 'example-placeholder', DATA_DIR: './data' });
  const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now });
  expectedUserId = await authService.setPassword('fixture-user', 'fixture-token');
  app = buildApp({ config, db, authService, secureCookies: false, now });
  const login = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: csrf,
    payload: { username: 'fixture-user', password: 'fixture-token' } });
  const session = login.cookies[0]!;
  cookie = session.name + '=' + session.value;
});
afterEach(async () => { await app.close(); db.close(); });

describe('spending alerts', () => {
  it('defaults to the Beijing month without writing settings or inventing a zero budget', async () => {
    spend(99_999, start);
    spend(200_000, start - 1);
    const before = db.prepare('SELECT count(*) FROM settings').get();
    const page = await list();
    expect(page).toMatchObject({ userId: expectedUserId, month, revision: 0, settings: defaults,
      items: [], total: 0, limit: 50, offset: 0 });
    expect((await list('?month=2026-11')).items[0]).toMatchObject({ kind: 'large', amountCents: 200_000 });
    expect(await list('?month=2026-12&offset=0')).toEqual(page);
    expect(db.prepare('SELECT count(*) FROM settings').get()).toEqual(before);
  });

  it('distinguishes CSV replay from two distinct date-only purchases and links both originals', async () => {
    // CSV uses the deployment's local calendar; stay inside December in both UTC and Beijing.
    const purchaseDate = new Date(2026, 11, 2, 12).getTime();
    const importedDate = new Date(2026, 11, 2).getTime();
    const original = spend(2_500, purchaseDate, { note: '只在原单显示' });
    const second = spend(2_500, purchaseDate + 60_000);
    const csv = new PortabilityService(db, { dataDir: '.' });
    const data = csv.exportTransactionsCsv();
    db.prepare('DELETE FROM transactions').run();
    expect(csv.importTransactionsCsv(data).inserted).toBe(2);
    const page = await list();
    // The regular CSV format preserves dates, not times. Equal timestamps are ordered by bill ID.
    expect(page.items).toMatchObject([{ kind: 'duplicate', amountCents: 2_500, baselineCents: null,
      transactions: [original.id, second.id].sort().map(id => ({ id, date: importedDate })) }]);
    expect(JSON.stringify(page)).not.toContain('只在原单显示');
    for (const source of page.items[0].transactions) {
      const bill = (await get('/api/v1/transactions/' + source.id)).json();
      expect(bill).toMatchObject({ id: source.id, amountCents: source.amountCents, date: source.date });
    }
    expect(csv.importTransactionsCsv(data).inserted).toBe(0);
    expect(await list()).toEqual(page);
    expect((await list('?month=2026-11')).items).toEqual([]);
    expect((await get('/api/v1/ledger-entries')).json().total).toBe(2);
  });

  it('only flags an actual cross-month pair in the newer month and respects the selected minutes', async () => {
    const a = spend(2_500, start - 60_000);
    const b = spend(2_500, start + 240_000);
    expect((await list()).items).toMatchObject([{ kind: 'duplicate', transactions: [{ id: b.id }, { id: a.id }] }]);
    expect((await list('?month=2026-11')).items).toEqual([]);
    expect((await configure({ duplicateMinutes: 4, spikePercent: null })).json().total).toBe(0);
    const updated = (await configure({ duplicateMinutes: 5, spikePercent: null }, 1)).json();
    expect(updated.items).toMatchObject([{ kind: 'duplicate' }]);
    expect((await ignore(updated.items[0].id, 2)).json().total).toBe(0);
    expect((await get('/api/v1/accounts/balances')).json().totalBalanceCents).toBe(-5_000);
  });

  it('matches monthly gross budgets across shared refunds, transfers and booked future expenses', async () => {
    const a = spend(100_000, start);
    const b = spend(20_000, start + day);
    // Simulate a previously booked future entry without weakening the normal entry-date guard.
    const future = spend(40_000);
    db.prepare('UPDATE transactions SET date = ? WHERE id = ?').run(start + 20 * day, future.id);
    bills.create({ accountId, categoryId: 'builtin-income-refund', date: now(), type: 1,
      amountCents: 110_000, isRefund: true, refundLinkedTxIds: [a.id, b.id] });
    bills.create({ accountId, categoryId: 'builtin-income-other', date: now(), type: 1, amountCents: 200_000 });
    db.prepare('INSERT INTO accounts (id,name,type,updated_at) VALUES (?,?,1,?)').run('alt', '转入账户', now());
    new TransferService(db, { now }).create({ fromAccountId: accountId, toAccountId: 'alt', date: now(), amountCents: 230_000 });
    const saved = budget.save({ month, totalCents: 200_000, expectedRevision: 0, categories: [{ categoryId, limitCents: 150_000 }] });
    expect(saved).toMatchObject({ usedCents: 160_000, refundIncomeCents: 110_000 });
    const page = await list();
    expect(page.total).toBe(3);
    expect(page.items).toEqual(expect.arrayContaining([
      expect.objectContaining({ kind: 'large', amountCents: 100_000 }),
      expect.objectContaining({ kind: 'budget', categoryId: null, categoryName: null, amountCents: saved.usedCents, baselineCents: 200_000 }),
      expect.objectContaining({ kind: 'budget', categoryId, amountCents: saved.categories[0]!.usedCents, baselineCents: 150_000 }),
    ]));
    expect(page.items[0].transactions).toHaveLength(3);
    bills.softDelete(future.id);
    expect((await list()).total).toBe(2);
  });

  it('requires enough category activity in all four months and handles deletion, restoration and dismissal', async () => {
    for (const m of [8, 9, 10]) {
      for (const d of [1, 2, 3]) spend(1_000, Date.UTC(2026, m, d));
    }
    spend(2_000, start);
    spend(2_000, start + day);
    expect((await list()).items).toEqual([]);
    const third = spend(2_000, start + 2 * day);
    const page = await list();
    expect(page.items).toMatchObject([{ kind: 'spike', categoryId, amountCents: 6_000, baselineCents: 3_000 }]);
    expect(page.items[0].transactions[0].id).toBe(third.id);
    bills.softDelete(third.id);
    expect((await list()).items).toEqual([]);
    bills.restore(third.id);
    const id = page.items[0].id;
    expect((await ignore(id)).json()).toMatchObject({ revision: 1, items: [] });
    spend(10_000, now());
    expect((await list()).items).toEqual([]);
    expect((await configure({ spikePercent: 250 }, 1)).json().items[0].id).not.toBe(id);
  });

  it('keeps warnings dismissed until spending hits the limit or the user revises it', async () => {
    budget.save({ month, expectedRevision: 0, totalCents: 10_000, categories: [] });
    spend(8_000);
    const id = (await list()).items[0].id;
    expect((await ignore(id)).json()).toMatchObject({ revision: 1, items: [] });
    spend(1_999);
    expect((await list()).total).toBe(0);
    spend(1);
    const atLimit = (await list()).items[0];
    expect(atLimit.id).not.toBe(id);
    expect((await ignore(atLimit.id, 1)).statusCode).toBe(200);
    budget.save({ month, expectedRevision: 1, totalCents: 0, categories: [] });
    expect((await list()).items).toMatchObject([{ kind: 'budget', amountCents: 10_000, baselineCents: 0 }]);
  });

  it('keeps controls separate from ledger writes and preserves them after a full database restore', async () => {
    const first = spend(120_000);
    const other = spend(110_000, start);
    const ledger = () => Promise.all(['/accounts/balances', '/ledger-entries', '/budget/monthly', '/stats/report?kind=month&month=' + month]
      .map(async url => (await get('/api/v1' + url)).json()));
    const before = await ledger();
    const page = await list();
    expect(page.items[0].transactions[0].id).toBe(first.id);
    const id = page.items[0].id;
    expect((await ignore(id)).json().items).toMatchObject([{ transactions: [{ id: other.id }] }]);
    expect((await ignore(id)).statusCode).toBe(409);
    expect((await configure({ enabled: false }, 1)).json()).toMatchObject({ revision: 2, total: 0 });
    expect((await configure({ largeCents: null }, 2)).json()).toMatchObject({ revision: 3, total: 0 });
    expect((await configure({}, 3)).json()).toMatchObject({ revision: 4, total: 1 });
    expect(await ledger()).toEqual(before);
    const restored = new Database(db.serialize());
    try {
      initializeDatabase(restored, null);
      initializeDatabase(restored, null);
      expect(new SpendingAlertsService(restored, expectedUserId, now).list({})).toEqual(await list());
    } finally { restored.close(); }
    bills.update(first.id, { amountCents: 150_000 });
    expect((await list()).total).toBe(2);
    expect((await ignore(id, 4)).statusCode).toBe(409);
    expect((await list()).revision).toBe(4);
  });

  it('rejects stale, deleted or fabricated targets and stale settings without partial writes', async () => {
    const bill = spend(100_000);
    const id = (await list()).items[0].id;
    bills.softDelete(bill.id);
    expect((await ignore(id)).statusCode).toBe(409);
    expect((await ignore('a'.repeat(64))).statusCode).toBe(409);
    expect((await configure({ largeCents: 50_000 })).statusCode).toBe(200);
    expect((await configure({ enabled: false })).statusCode).toBe(409);
    bills.restore(bill.id);
    expect((await list()).items[0].id).not.toBe(id);
    expect((await list()).revision).toBe(1);
  });

  it('rolls a dismissal back when saving its revision fails and accepts a clean retry', async () => {
    spend(105_000);
    expect((await configure({ largeCents: 105_000 })).statusCode).toBe(200);
    const before = await list();
    db.exec("CREATE TEMP TRIGGER reject_revision BEFORE UPDATE ON settings WHEN OLD.key LIKE 'spending-alerts:%' " +
      "BEGIN SELECT RAISE(ABORT, 'fixture revision failure'); END");
    const service = new SpendingAlertsService(db, expectedUserId, now);
    const alertId = before.items[0].id;
    expect(() => service.change('ignore', { expectedUserId, month, expectedRevision: 1, alertId })).toThrow(/fixture revision failure/);
    db.exec('DROP TRIGGER reject_revision');
    expect(await list()).toEqual(before);
    expect((await ignore(alertId, 1)).json()).toMatchObject({ revision: 2, items: [] });
  });

  it('keeps historical expenses and their references after account deactivation and category removal', async () => {
    const original = spend(123_400);
    db.prepare('UPDATE accounts SET disabled = 1 WHERE id = ?').run(accountId);
    db.prepare('UPDATE categories SET deleted = 1 WHERE id = ?').run(categoryId);
    const page = await list();
    expect(page.items).toMatchObject([{ kind: 'large', categoryId, transactions: [{ id: original.id }] }]);
    const source = page.items[0].transactions[0];
    expect(source.accountName).toBeTruthy();
    expect(source.categoryName).toBe(page.items[0].categoryName);
    expect((await get('/api/v1/transactions/' + original.id)).statusCode).toBe(200);
  });

  it('uses one version across pages and checks off-page dismissals against live data', async () => {
    for (let i = 0; i < 55; ++i) spend(100_000 + i, start + i);
    const first = await list();
    const second = await list('?offset=50');
    expect(first.items).toHaveLength(50);
    expect(second).toMatchObject({ offset: 50, total: 55, snapshot: first.snapshot });
    expect(new Set([...first.items, ...second.items].map(a => a.id)).size).toBe(55);
    bills.update(second.items[1].transactions[0].id, { amountCents: 150_000 });
    const fresh = await list();
    expect(fresh.items).toEqual(first.items);
    expect(fresh.snapshot).not.toBe(first.snapshot);
    expect((await ignore(second.items[0].id)).json()).toMatchObject({ offset: 0, total: 54, revision: 1 });
    expect((await list('?offset=54')).items).toEqual([]);
  });

  it('requires a session and CSRF and rejects invalid filters, settings and dismissal requests', async () => {
    expect((await app.inject({ url: path })).statusCode).toBe(401);
    for (const action of ['settings', 'ignore']) {
      const url = path + '/' + action;
      expect((await app.inject({ method: 'PUT', url, headers: csrf, payload: {} })).statusCode).toBe(401);
      expect((await app.inject({ method: 'PUT', url, headers: { cookie }, payload: {} })).statusCode).toBe(403);
      expect((await app.inject({ method: 'PUT', url, headers: { cookie, ...csrf }, payload: [] })).statusCode).toBe(400);
    }
    for (const query of ['month=', 'month=2026-13', 'month=1999-12', 'month=2026-12&month=2026-12',
      'offset=-1', 'offset=01', 'offset=9.1', 'offset=9007199254740992', 'offset=0&offset=1', 'userId=fake']) {
      expect((await get(path + '?' + query)).statusCode).toBe(400);
    }
    for (const fields of [{ settings: {} }, { settings: defaults, month: null }, { settings: defaults, extra: 1 },
      { settings: defaults, expectedRevision: -1 }, { settings: defaults, expectedRevision: '0' },
      { settings: { ...defaults, largeCents: 0 } }, { settings: { ...defaults, budgetPercent: 101 } }]) {
      expect((await put('settings', fields)).statusCode).toBe(400);
    }
    expect((await ignore('invalid')).statusCode).toBe(400);
    expect((await list()).revision).toBe(0);
  });
});
