import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { AuthService } from '../src/services/auth-service.js';
import { listLedgerEntries } from '../src/services/ledger-entries.js';
import { SESSION_COOKIE } from '../src/plugins/auth.js';

const now = Date.UTC(2026, 11, 15, 4);
const account = 'builtin-default-account';
const calendarPath = 'ledger-entries/daily-summary?timeZone=Asia/Shanghai';
const calendar = calendarPath + '&from=' + (now - 1) + '&to=' + (now + 1);
const csrf = { 'x-requested-with': 'fetch' };
let db: Db;
let app: FastifyInstance;
let cookie: string;

beforeEach(async () => {
  db = new Database(':memory:');
  initializeDatabase(db, null);
  const username = 'fixture';
  const password = 'example-placeholder';
  const config = loadConfig({
    NODE_ENV: 'test', LOG_LEVEL: 'silent', DATA_DIR: './data',
    JIZHANG_USERNAME: username, JIZHANG_PASSWORD_HASH: 'example-placeholder',
  });
  const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now: () => now });
  await authService.setPassword(username, password);
  app = buildApp({ config, db, authService, secureCookies: false, now: () => now });
  const login = await app.inject({
    method: 'POST', url: '/api/v1/auth/login', headers: csrf, payload: { username, password },
  });
  expect(login.statusCode).toBe(200);
  cookie = SESSION_COOKIE + '=' + login.cookies.find((entry) => entry.name === SESSION_COOKIE)!.value;
});

afterEach(async () => {
  await app.close();
  closeDatabase(db);
});

async function get(path: string) {
  const response = await app.inject({ method: 'GET', url: '/api/v1/' + path, headers: { cookie } });
  expect(response.statusCode, response.body).toBe(200);
  return response.json();
}

async function create(path: string, payload: Record<string, unknown>) {
  const response = await app.inject({ method: 'POST', url: '/api/v1/' + path, headers: { ...csrf, cookie }, payload });
  expect(response.statusCode, response.body).toBe(201);
  return response.json() as { id: string };
}

async function salary() {
  const { config } = await get('financial-funds/config');
  return create('salaries', {
    contractVersion: 1, expectedFundConfigRevision: config.revision, operationId: randomUUID(),
    amountCents: 800_000, date: now, accountId: account,
  });
}

it('keeps the separate salary and transaction lists while matching the home income', async () => {
  const { id } = await salary();
  expect((await get('stats/monthly-trend?months=1')).items).toMatchObject([
    { incomeCents: 800_000, salaryIncomeCents: 800_000 },
  ]);
  expect((await get('transactions?type=1')).total).toBe(0);
  expect((await get(calendar)).items).toEqual([
    { day: '2026-12-15', incomeCents: 800_000, expenseCents: 0, count: 1 },
  ]);
  expect((await get('salaries')).items).toMatchObject([{ id }]);
  expect(await get('ledger-entries?kind=income')).toMatchObject({
    total: 1, items: [{ id, source: 'salary', kind: 'salary', amountCents: 800_000 }],
    summary: { incomeCents: 800_000, expenseCents: 0, surplusCents: 800_000, transferCents: 0 },
  });
});

it('counts shared refunds once, leaves salary out of category rankings and transfers out of cash flow', async () => {
  await salary();
  const other = await create('accounts', { name: '备用', type: 1, initialBalanceCents: 0 });
  const expense = { type: 0, date: now - 1, accountId: account, categoryId: 'builtin-expense-food' };
  const first = await create('transactions', { ...expense, amountCents: 6000 });
  const second = await create('transactions', { ...expense, amountCents: 4000 });
  const refund = await create('transactions', {
    type: 1, date: now, accountId: account, categoryId: 'builtin-income-refund',
    amountCents: 3000, isRefund: true, refundLinkedTxIds: [first.id, second.id],
  });
  const transfer = await create('transfers', {
    amountCents: 1000, date: now, fromAccountId: account, toAccountId: other.id,
  });
  const summary = {
    incomeCents: 803_000, salaryIncomeCents: 800_000, refundIncomeCents: 3000,
    expenseCents: 10_000, surplusCents: 793_000,
  };
  expect(await get('ledger-entries')).toMatchObject({ total: 5, summary: { ...summary, transferCents: 1000 } });
  expect((await get(calendar)).items).toEqual([
    { day: '2026-12-15', incomeCents: 803_000, expenseCents: 10_000, count: 4 },
  ]);
  expect((await get(calendar + '&accountId=' + other.id)).items).toEqual([]);
  expect(await get('ledger-entries?kind=cashflow&limit=3')).toMatchObject({
    total: 4, items: [{ kind: 'salary' }, { kind: 'refund' }, { kind: 'expense' }],
    summary: { ...summary, transferCents: 0 },
  });
  const breakdown = { ordinaryIncomeCents: 0, incomeExcludingRefundsCents: 800_000, netConsumptionCents: 7000 };
  expect(await get('stats/report?kind=month&month=2026-12')).toMatchObject({
    summary: { ...summary, ...breakdown, categorizedIncomeCents: 3000 },
    incomeCategories: [{ categoryId: 'builtin-income-refund', amountCents: 3000, ratio: 1 }],
  });
  expect((await get('stats/monthly-trend?months=1')).items).toMatchObject([
    { ...breakdown, incomeCents: 803_000, netExpenseCents: 10_000, surplusCents: 793_000 },
  ]);
  expect((await get('accounts/balances')).totalBalanceCents).toBe(793_000);
  expect(await get('ledger-entries?kind=refund')).toMatchObject({
    total: 1, items: [{ id: refund.id, kind: 'refund', source: 'transaction' }],
  });
  expect(await get('ledger-entries?accountId=' + account)).toMatchObject({ total: 5 });
  expect(await get('ledger-entries?accountId=' + other.id)).toMatchObject({
    total: 1, items: [{ id: transfer.id, source: 'transfer', fromAccountId: account, toAccountId: other.id }],
    summary: { incomeCents: 0, expenseCents: 0, surplusCents: 0, transferCents: 1000 },
  });
  expect((await get('ledger-entries?from=' + (now - 1) + '&to=' + now)).total).toBe(2);
  expect((await get('ledger-entries?from=' + now + '&kind=income')).total).toBe(2);
  expect((await get('ledger-entries?kind=ordinary')).total).toBe(0);
  expect((await get('ledger-entries?kind=expense')).summary.surplusCents).toBe(-10_000);

  // Salary categories appear in history while retaining their original bill source.
  await create('transactions', {
    type: 1, date: now, amountCents: 99, categoryId: 'builtin-income-salary', accountId: other.id,
  });
  expect(await get('ledger-entries?kind=ordinary')).toMatchObject({ total: 0 });
  expect(await get('ledger-entries?kind=salary&accountId=' + other.id)).toMatchObject({
    total: 1, items: [{ kind: 'salary', source: 'transaction' }], summary: { incomeCents: 99 },
  });
  expect((await get('ledger-entries?kind=salary')).total).toBe(2);
  expect((await get('ledger-entries?kind=income')).summary.incomeCents).toBe(803_099);
  expect((await get('stats/report?kind=month&accountId=' + other.id)).summary).toMatchObject({
    ordinaryIncomeCents: 0, incomeExcludingRefundsCents: 99, salaryIncomeCents: 99, netConsumptionCents: 0,
  });
  expect((await app.inject({
    method: 'DELETE', url: '/api/v1/transfers/' + transfer.id, headers: { cookie, ...csrf },
  })).statusCode).toBe(204);
  expect(await get('ledger-entries?kind=transfer')).toMatchObject({ total: 0, summary: { transferCents: 0 } });
});

it('drills into monthly totals by income source and keeps refunds in their receiving scope', async () => {
  const standalone = await salary();
  const scoped = '&from=' + (now - 1) + '&to=' + (now + 1) + '&accountId=' + account;
  const income = { type: 1, accountId: account, date: now };
  const categorized = await create('transactions', {
    ...income, amountCents: 100, categoryId: 'builtin-income-salary',
  });
  await create('transactions', { ...income, amountCents: 1200, categoryId: 'builtin-income-other' });
  const expense = await create('transactions', {
    type: 0, date: now - 1, accountId: account, categoryId: 'builtin-expense-food', amountCents: 6000,
  });
  const refund = await create('transactions', {
    ...income, amountCents: 3000, categoryId: 'builtin-income-refund', isRefund: true, refundLinkedTxIds: [expense.id],
  });
  const other = await create('accounts', { name: '备用', type: 1, initialBalanceCents: 0 });
  await create('transfers', { amountCents: 1000, date: now, fromAccountId: account, toAccountId: other.id });
  await create('transactions', { ...income, accountId: other.id, amountCents: 99, categoryId: 'builtin-income-other' });
  const { summary } = await get('stats/monthly-report?month=2026-12&accountId=' + account);
  const page = (kind: string) => get('ledger-entries?kind=' + kind + scoped);
  const separate = await page('standaloneIncome');
  expect(separate).toMatchObject({ total: 1, items: [{ id: standalone.id }], summary: { incomeCents: 800_000 } });
  const ranked = await page('categorizedIncome');
  expect(ranked).toMatchObject({ total: 3, summary: { incomeCents: summary.categorizedIncomeCents, salaryIncomeCents: 100 } });
  expect(ranked.items).toContainEqual(expect.objectContaining({ id: categorized.id, source: 'transaction' }));
  expect(ranked.summary.incomeCents + separate.summary.incomeCents).toBe(summary.incomeCents);
  expect(await page('incomeExcludingRefunds')).toMatchObject({
    total: 3, summary: { incomeCents: summary.incomeExcludingRefundsCents, salaryIncomeCents: 800_100, refundIncomeCents: 0 },
  });
  expect(await page('netConsumption')).toMatchObject({ total: 2, items: [{ id: refund.id }, { id: expense.id }],
    summary: { transferCents: 0, netConsumptionCents: summary.netConsumptionCents, expenseCents: 6000, refundIncomeCents: 3000 } });
  expect(await get('ledger-entries?kind=netConsumption&from=' + now)).toMatchObject({
    total: 1, items: [{ id: refund.id }], summary: { netConsumptionCents: -3000, expenseCents: 0 },
  });
});

it('attributes a linked refund to its receipt month and receiving account, including after restore', async () => {
  const receiving = await create('accounts', { name: '退款账户', type: 1, initialBalanceCents: 0 });
  const expense = await create('transactions', {
    type: 0, date: Date.UTC(2026, 10, 30, 4), categoryId: 'builtin-expense-food', accountId: account, amountCents: 10_000,
  });
  const refund = await create('transactions', {
    type: 1, date: now, categoryId: 'builtin-income-refund', accountId: receiving.id, amountCents: 3000,
    isRefund: true, refundLinkedTxIds: [expense.id],
  });
  const current = {
    incomeCents: 3000, salaryIncomeCents: 0, ordinaryIncomeCents: 0, refundIncomeCents: 3000,
    incomeExcludingRefundsCents: 0, netConsumptionCents: -3000, surplusCents: 3000,
  };
  const previous = { incomeCents: 0, refundIncomeCents: 0, netConsumptionCents: 10_000, surplusCents: -10_000 };
  const path = 'stats/report?kind=month&month=2026-12';
  const report = await get(path);
  const net = 'ledger-entries?kind=netConsumption&from=' + report.window.from + '&to=' + report.window.to;
  expect(await get(net + '&accountId=' + receiving.id)).toMatchObject({
    total: 1, items: [{ id: refund.id }], summary: { netConsumptionCents: -3000 },
  });
  expect(await get(net + '&accountId=' + account)).toMatchObject({ total: 0, summary: { netConsumptionCents: 0 } });
  expect(report.summary).toMatchObject({ ...current, expenseCents: 0 });
  expect(report.previous).toMatchObject({ ...previous, expenseCents: 10_000 });
  const points = [{ ...previous, netExpenseCents: 10_000 }, { ...current, netExpenseCents: 0 }];
  expect(report.trend.items.slice(-2)).toMatchObject(points);
  expect((await get('stats/monthly-trend?months=2')).items).toMatchObject(points);
  expect((await get(path + '&accountId=' + receiving.id)).summary).toEqual(report.summary);
  expect((await get(path + '&accountId=' + account)).summary).toMatchObject({ refundIncomeCents: 0, netConsumptionCents: 0 });
  const range = 'stats/report?kind=custom&start=2026-11-30&end=2026-12-31';
  expect((await get(range)).summary).toMatchObject({ expenseCents: 10_000, netConsumptionCents: 7000, surplusCents: -7000 });
  const headers = { cookie, ...csrf };
  const refundDay = [{ day: '2026-12-15', incomeCents: 3000, expenseCents: 0, count: 1 }];
  expect((await get(calendar + '&accountId=' + receiving.id)).items).toEqual(refundDay);
  expect((await get(calendar + '&accountId=' + account)).items).toEqual([]);
  expect((await app.inject({ method: 'DELETE', url: '/api/v1/transactions/' + refund.id, headers })).statusCode).toBe(204);
  expect((await get(calendar)).items).toEqual([]);
  expect((await get(path)).summary).toMatchObject({ incomeCents: 0, refundIncomeCents: 0, netConsumptionCents: 0 });
  expect((await app.inject({ method: 'POST', url: '/api/v1/trash/' + refund.id + '/restore', headers })).statusCode).toBe(200);
  expect((await get(calendar)).items).toEqual(refundDay);
  expect((await get(path)).summary).toEqual(report.summary);
});

it('keeps income-only days and both directions across Beijing midnight within the exact window', async () => {
  const midnight = Date.UTC(2026, 11, 15, 16);
  const other = await create('accounts', { name: '备用', type: 1, initialBalanceCents: 0 });
  const income = { type: 1, categoryId: 'builtin-income-other', accountId: account, amountCents: 125 };
  for (const offset of [-2, -1, 0, 1]) {
    await create('transactions', { ...income, date: midnight + offset });
  }
  await create('transactions', { ...income, date: midnight, accountId: other.id });
  await create('transactions', {
    type: 0, categoryId: 'builtin-expense-food', accountId: account, date: midnight, amountCents: 250,
  });
  const scope = '&from=' + (midnight - 1) + '&to=' + (midnight + 1) + '&accountId=' + account;
  expect((await get('ledger-entries/daily-summary?timeZone=Asia/Shanghai' + scope)).items).toEqual([
    { day: '2026-12-16', incomeCents: 125, expenseCents: 250, count: 2 },
    { day: '2026-12-15', incomeCents: 125, expenseCents: 0, count: 1 },
  ]);
  expect(await get('ledger-entries?kind=cashflow' + scope)).toMatchObject({
    total: 3, summary: { incomeCents: 250, expenseCents: 250 },
  });
});

it('orders identical times and IDs by source, paginates past 200 salaries and detects off-page changes', async () => {
  const insert = db.prepare('INSERT INTO salary_records (id, date, updated_at, amount_cents) VALUES (?, ?, ?, 1)');
  for (let i = 200; i >= 0; --i) insert.run('salary-' + String(i).padStart(3, '0'), now, now);
  const id = 'same-id';
  insert.run(id, now, now);
  db.prepare(`INSERT INTO transactions (id, date, updated_at, type, amount_cents, account_id, category_id)
    VALUES (?, ?, ?, 0, 5, ?, 'builtin-expense-food')`).run(id, now, now, account);
  db.prepare(`INSERT INTO transfers (id, date, updated_at, from_account_id, to_account_id, amount_cents)
    VALUES (?, ?, ?, ?, 'other', 10)`).run(id, now, now, account);

  const all = await get('ledger-entries?limit=500');
  expect(all).toMatchObject({ total: 204, summary: { incomeCents: 202, transferCents: 10, surplusCents: 197 } });
  expect(all.items.slice(-3)).toMatchObject([{ id, source: 'salary' }, { id, source: 'transaction' }, { id, source: 'transfer' }]);
  const loaded = [];
  for (let offset = 0; offset < 204; offset += 29) {
    const page = await get('ledger-entries?limit=29&offset=' + offset);
    expect(page).toMatchObject({ total: 204, revision: all.revision, summary: all.summary, offset, limit: 29 });
    loaded.push(...page.items);
  }
  expect(loaded).toEqual(all.items);
  expect((await get('ledger-entries?offset=204')).items).toEqual([]);
  db.prepare("UPDATE salary_records SET note = '校正' WHERE id = ?").run(id);
  expect((await get('ledger-entries?limit=1')).revision).not.toBe(all.revision);
  db.prepare('UPDATE salary_records SET deleted = 1 WHERE id = ?').run(id);
  expect((await get('ledger-entries?kind=salary')).total).toBe(201);
});

it('removes and restores a deleted bill and its contribution in the same scope', async () => {
  const { id } = await create('transactions', {
    type: 0, date: now, accountId: account, categoryId: 'builtin-expense-food', amountCents: 600,
  });
  const live = await get('ledger-entries');
  expect(live.summary.expenseCents).toBe(600);
  const headers = { cookie, ...csrf };
  expect((await app.inject({ method: 'DELETE', url: '/api/v1/transactions/' + id, headers })).statusCode).toBe(204);
  expect(await get('ledger-entries')).toMatchObject({ total: 0, items: [], summary: { expenseCents: 0 } });
  expect((await app.inject({ method: 'POST', url: '/api/v1/trash/' + id + '/restore', headers })).statusCode).toBe(200);
  expect(await get('ledger-entries')).toMatchObject({ total: 1, items: [{ id }], summary: live.summary });
});

it('guards the route, rejects ambiguous scopes and refuses unsafe cent totals', async () => {
  const url = '/api/v1/ledger-entries';
  expect((await app.inject({ method: 'GET', url })).statusCode).toBe(401);
  const invalid = ['limit=0', 'limit=501', 'offset=0.5', 'from=-1', 'from=2&to=2', 'to=9007199254740992',
    'kind=all&kind=expense', 'kind=other', 'accountId=', 'accountId=a&accountId=b', 'includeDeleted=true'];
  for (const query of invalid) {
    const response = await app.inject({ method: 'GET', url: url + '?' + query, headers: { cookie } });
    expect(response.statusCode, query).toBe(400);
  }
  const daily = '/api/v1/' + calendar;
  expect((await app.inject({ method: 'GET', url: daily })).statusCode).toBe(401);
  for (const path of [
    daily + '&type=0', daily + '&accountId=a&accountId=b', daily + '&from=0',
    daily.replace('Asia/Shanghai', 'UTC'), '/api/v1/' + calendarPath + '&from=0&to=2851200000',
    '/api/v1/' + calendarPath + '&from=0', '/api/v1/' + calendarPath + '&from=1&to=1',
  ]) {
    expect((await app.inject({ method: 'GET', url: path, headers: { cookie } })).statusCode, path).toBe(400);
  }
  for (const id of ['one', 'two']) {
    db.prepare('INSERT INTO salary_records (id, amount_cents, date, updated_at) VALUES (?, ?, ?, ?)')
      .run(id, Number.MAX_SAFE_INTEGER, now, now);
  }
  expect((await app.inject({ method: 'GET', url, headers: { cookie } })).statusCode).toBe(400);
  expect((await app.inject({ method: 'GET', url: daily, headers: { cookie } })).statusCode).toBe(400);
});

it('limits subsequent reads to the page, isolates scopes and never caches an uncommitted summary', () => {
  const statements: string[] = [];
  const ledger = new Database(':memory:', { verbose: sql => statements.push(String(sql)) });
  try {
    initializeDatabase(ledger, null);
    ledger.prepare("INSERT INTO salary_records (id, date, updated_at, amount_cents) VALUES ('s', ?, ?, 500)").run(now, now);
    ledger.prepare(`INSERT INTO transactions (id, date, updated_at, type, amount_cents, account_id, category_id)
      VALUES ('a', ?, ?, 0, 10, ?, 'builtin-expense-food')`).run(now, now, account);
    const first = listLedgerEntries(ledger, { limit: '1' });
    first.summary.incomeCents = 0; // a caller cannot mutate the next response
    statements.length = 0;
    const next = listLedgerEntries(ledger, { offset: '1', limit: '2', kind: 'all' });
    expect(next).toMatchObject({ revision: first.revision, total: 2, items: [{ id: 'a' }],
      summary: { incomeCents: 500, expenseCents: 10 } });
    expect(statements.filter(sql => sql.includes('FROM transactions'))).toEqual([expect.stringMatching(/LIMIT 2(?:\.0)? OFFSET 1(?:\.0)?$/)]);
    expect(listLedgerEntries(db, {}).total).toBe(0);
    expect(listLedgerEntries(ledger, { accountId: 'other' }).total).toBe(0);
    expect(listLedgerEntries(ledger, { accountId: account, from: String(now) }).total).toBe(2);
    expect(listLedgerEntries(ledger, { accountId: account, from: String(now + 1) }).total).toBe(0);
    expect(listLedgerEntries(ledger, { to: String(now) }).total).toBe(0);
    expect(listLedgerEntries(ledger, { kind: 'expense' }).total).toBe(1);
    expect(listLedgerEntries(ledger, { kind: 'salary' }).summary.incomeCents).toBe(500);

    expect(ledger.transaction(() => {
      ledger.exec('UPDATE salary_records SET amount_cents = 100');
      expect(listLedgerEntries(ledger, { kind: 'salary' }).summary.incomeCents).toBe(100);
      throw new Error('test rollback');
    })).toThrow('test rollback');
    expect(listLedgerEntries(ledger, { kind: 'salary' }).summary.incomeCents).toBe(500);
  } finally {
    ledger.close();
  }
});

it('invalidates the same scope after off-page writes to each source and another connection', () => {
  const dir = mkdtempSync(join(tmpdir(), 'ledger-pages-'));
  const path = join(dir, 'ledger.sqlite');
  const reader = new Database(path);
  const writer = new Database(path);
  try {
    reader.pragma('journal_mode = WAL');
    initializeDatabase(reader, null);
    reader.exec(`
      INSERT INTO salary_records (id, date, updated_at, amount_cents) VALUES ('s', 1, 1, 120);
      INSERT INTO transactions (id, date, updated_at, type, amount_cents, account_id, category_id)
        VALUES ('a', 3, 1, 0, 100, 'builtin-default-account', 'builtin-expense-food'),
               ('b', 2, 1, 1, 50, 'builtin-default-account', 'builtin-income-other');
      INSERT INTO transfers (id, date, updated_at, from_account_id, to_account_id, amount_cents)
        VALUES ('t', 1, 1, 'builtin-default-account', 'other', 10);
    `);
    const page = () => listLedgerEntries(reader, { limit: '1' });
    let previous = page();
    for (const table of ['transactions', 'salary_records', 'transfers']) {
      reader.exec(`UPDATE ${table} SET note = '核对' WHERE date < 3`);
      const after = page();
      expect(after.items).toEqual(previous.items);
      expect(after.summary).toEqual(previous.summary);
      expect(after.revision).not.toBe(previous.revision);
      previous = after;
    }
    writer.exec("UPDATE transactions SET deleted = 1 WHERE id = 'b'");
    expect(page()).toMatchObject({ total: 3, summary: { incomeCents: 120 } });
    writer.exec("UPDATE transactions SET deleted = 0 WHERE id = 'b'");
    expect(page()).toEqual(previous);
    writer.exec("UPDATE categories SET name = '工资' WHERE id = 'builtin-income-other'");
    expect(page()).toMatchObject({ summary: { salaryIncomeCents: 170 } });
    expect(page().revision).not.toBe(previous.revision);
  } finally {
    writer.close();
    reader.close();
    rmSync(dir, { recursive: true, force: true });
  }
});
