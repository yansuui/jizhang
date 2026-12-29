import { randomUUID } from 'node:crypto';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { SESSION_COOKIE } from '../src/plugins/auth.js';
import { AuthService } from '../src/services/auth-service.js';
import { salaryCorrectionSnapshot } from '../src/services/salary-correction-service.js';
import type { SalaryDetailDto } from '../src/services/salary-service.js';

const now = Date.UTC(2026, 11, 15, 4);
const accountId = 'builtin-default-account';
const csrf = { 'x-requested-with': 'fetch' };
let db: Db;
let app: FastifyInstance;
let cookie: string;
beforeEach(async () => {
  db = new Database(':memory:');
  initializeDatabase(db, null);
  const config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', DATA_DIR: './data',
    JIZHANG_USERNAME: 'fixture', JIZHANG_PASSWORD_HASH: 'example-placeholder' });
  const authService = new AuthService(db, { sessionTtlDays: 30, now: () => now });
  await authService.setPassword('fixture', 'example-placeholder');
  app = buildApp({ config, db, authService, secureCookies: false, now: () => now });
  const login = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: csrf,
    payload: { username: 'fixture', password: 'example-placeholder' } });
  expect(login.statusCode).toBe(200);
  cookie = SESSION_COOKIE + '=' + login.cookies.find((item) => item.name === SESSION_COOKIE)!.value;
});
afterEach(async () => { await app.close(); closeDatabase(db); });
async function get(path: string) {
  const response = await app.inject({ method: 'GET', url: '/api/v1/' + path, headers: { cookie } });
  expect(response.statusCode, response.body).toBe(200);
  return response.json();
}
async function create(path: string, payload: Record<string, unknown>) {
  const response = await app.inject({ method: 'POST', url: '/api/v1/' + path, headers: { cookie, ...csrf }, payload });
  expect(response.statusCode, response.body).toBe(201);
  return response.json();
}
async function salary() {
  const { config } = await get('financial-funds/config');
  return create('salaries', { operationId: randomUUID(), contractVersion: 1,
    expectedFundConfigRevision: config.revision, accountId, date: now, amountCents: 12345, note: '示例收入' });
}
function correction(source: SalaryDetailDto, isRefund = false) {
  return { operationId: randomUUID(), expectedSalary: salaryCorrectionSnapshot(source), type: 1,
    amountCents: source.amountCents, date: source.date, accountId: source.accountId,
    categoryId: isRefund ? 'builtin-income-refund' : 'builtin-income-other',
    note: source.note, isRefund, fundPurpose: null, refundLinkedTxIds: [] as string[] };
}
const count = (table: string) => (db.prepare('SELECT COUNT(*) AS n FROM ' + table).get() as { n: number }).n;

it('lists both salary sources once, excludes ordinary income and every refund, and reconciles totals', async () => {
  const independent = await salary();
  const recorded = await create('transactions', { type: 1, amountCents: 5000, date: now,
    accountId, categoryId: 'builtin-income-salary', note: '六月工资', fundPurpose: null, operationId: randomUUID() });
  const ordinary = await create('transactions', { type: 1, amountCents: 1000, date: now,
    accountId, categoryId: 'builtin-income-other', note: '工资到账提示，仅作备注' });
  const expense = await create('transactions', { type: 0, amountCents: 500, date: now,
    accountId, categoryId: 'builtin-expense-food' });
  const refund = await create('transactions', { type: 1, amountCents: 300, date: now,
    accountId, categoryId: 'builtin-income-salary', isRefund: true, refundLinkedTxIds: [expense.id] });
  const history = await get('ledger-entries?kind=salary');
  expect(history.total).toBe(2);
  expect(history.items.map((row: { id: string }) => row.id).sort()).toEqual([independent.id, recorded.id].sort());
  expect(history.summary).toMatchObject({ incomeCents: 17345, salaryIncomeCents: 17345, refundIncomeCents: 0 });
  expect((await get('ledger-entries?kind=ordinary')).items.map((row: { id: string }) => row.id)).toEqual([ordinary.id]);
  expect((await get('ledger-entries?kind=refund')).items.map((row: { id: string }) => row.id)).toEqual([refund.id]);
  expect((await get('stats/report?kind=month&month=2026-12')).summary).toMatchObject({
    incomeCents: 18645, salaryIncomeCents: 17345, ordinaryIncomeCents: 1000, refundIncomeCents: 300,
    categorizedIncomeCents: 6300, surplusCents: 18145,
  });
  expect((await get('stats/monthly-trend?months=1')).items[0]).toMatchObject({
    incomeCents: 18645, salaryIncomeCents: 17345, ordinaryIncomeCents: 1000, refundIncomeCents: 300,
  });
  expect((await get('accounts/balances')).totalBalanceCents).toBe(18145);
  expect(count('salary_records')).toBe(1);
  expect(count('financial_fund_grants')).toBe(1);
});

it('uses exact salary categories including a renamed builtin, never fuzzy names', async () => {
  const category = await create('categories', { name: '工资', type: 1 });
  const almost = await create('categories', { name: '工资代收', type: 1 });
  for (const categoryId of [category.id, almost.id, 'builtin-income-salary']) {
    await create('transactions', { type: 1, amountCents: 100, date: now, accountId, categoryId });
  }
  db.prepare("UPDATE categories SET name='薪酬' WHERE id='builtin-income-salary'").run();
  expect((await get('ledger-entries?kind=salary')).total).toBe(2);
  expect((await get('ledger-entries?kind=ordinary')).total).toBe(1);
});

it.each([false, true])('corrects a salary to a bill with refund=%s, preserving cash and frozen ratios across retries', async (isRefund) => {
  const source = await salary();
  const request = correction(source, isRefund);
  if (isRefund) {
    const original = await create('transactions', { type: 0, amountCents: 20000, date: now - 1,
      accountId, categoryId: 'builtin-expense-food', fundPurpose: 'essentials' });
    request.refundLinkedTxIds = [original.id];
  }
  const beforeCash = (await get('accounts/balances')).totalBalanceCents;
  const beforeFunds = (await get('financial-funds/summary')).balances;
  const config = await app.inject({ method: 'PUT', url: '/api/v1/financial-funds/config', headers: { cookie, ...csrf },
    payload: { operationId: randomUUID(), expectedRevision: 0,
      ratiosBps: { growth: 10000, reserve: 0, essentials: 0, joy: 0 }, timeZone: 'Asia/Shanghai' } });
  expect(config.statusCode, config.body).toBe(200);
  const path = 'salaries/' + source.id + '/correction';
  const result = await create(path, request);
  expect(await create(path, request)).toEqual(result);
  expect(result).toMatchObject({ type: 1, amountCents: source.amountCents, isRefund, fundIncomeAllocated: true });
  expect((await get('ledger-entries?kind=salary')).total).toBe(0);
  expect((await get('salaries')).items).toEqual([]);
  expect((await get('ledger-entries?kind=' + (isRefund ? 'refund' : 'ordinary'))).total).toBe(1);
  expect((await get('accounts/balances')).totalBalanceCents).toBe(beforeCash);
  expect((await get('financial-funds/summary')).balances).toEqual(beforeFunds);
  const allocation = await get('financial-funds/income-allocations/' + result.id);
  expect(allocation.allocation.ratiosBps).toEqual(source.fundGrant.ratiosBps);
  expect(allocation.allocation.targets).toEqual(source.fundGrant.targets);
  const changed = await app.inject({ method: 'POST', url: '/api/v1/' + path, headers: { cookie, ...csrf },
    payload: { ...request, isRefund: !isRefund } });
  expect(changed.statusCode).toBe(409);
});

it('rejects invalid or stale corrections and rolls back every write on receipt failure', async () => {
  const source = await salary();
  const valid = correction(source);
  const path = '/api/v1/salaries/' + source.id + '/correction';
  for (const payload of [
    { ...valid, amountCents: source.amountCents + 1 }, { ...valid, categoryId: 'builtin-income-salary' },
    { ...valid, isRefund: true }, { ...valid, isRefund: true, refundLinkedTxIds: ['missing'] },
    { ...valid, expectedSalary: { ...valid.expectedSalary, note: 'changed' } },
  ]) {
    const response = await app.inject({ method: 'POST', url: path, headers: { cookie, ...csrf }, payload });
    expect([400, 409]).toContain(response.statusCode);
    expect(count('transactions')).toBe(0);
    expect((await get('salaries')).items).toHaveLength(1);
  }
  const operations = count('financial_operations');
  db.exec("CREATE TRIGGER fail_correction BEFORE INSERT ON financial_operations WHEN NEW.resource LIKE '%/correction' BEGIN SELECT RAISE(ABORT,'fixture correction rollback'); END");
  expect((await app.inject({ method: 'POST', url: path, headers: { cookie, ...csrf }, payload: valid })).statusCode).toBe(500);
  expect(count('transactions')).toBe(0);
  expect(count('financial_fund_income_allocations')).toBe(0);
  expect(count('financial_operations')).toBe(operations);
  expect((await get('salaries')).items).toHaveLength(1);
  expect((await get('financial-funds/summary')).balances).toEqual(source.fundGrant.targets);
});

it('requires authentication and CSRF for corrections', async () => {
  const source = await salary();
  const path = '/api/v1/salaries/' + source.id + '/correction';
  expect((await app.inject({ method: 'POST', url: path, headers: csrf, payload: correction(source) })).statusCode).toBe(401);
  expect((await app.inject({ method: 'POST', url: path, headers: { cookie }, payload: correction(source) })).statusCode).toBe(403);
});

it('rejects historical group grants rather than inventing an individual share', async () => {
  const source = await salary();
  db.prepare("UPDATE financial_fund_grants SET origin_kind='legacy-group' WHERE id=?").run(source.fundGrant.grantId);
  const response = await app.inject({ method: 'POST', url: '/api/v1/salaries/' + source.id + '/correction',
    headers: { cookie, ...csrf }, payload: correction(source) });
  expect(response.statusCode).toBe(409);
  expect(count('transactions')).toBe(0);
  expect((await get('salaries')).items).toHaveLength(1);
});
