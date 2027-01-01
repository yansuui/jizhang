import { randomUUID } from 'node:crypto';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { AuthService } from '../src/services/auth-service.js';
import { MasterDataService } from '../src/services/master-data-service.js';
import { MonthlyBudgetService } from '../src/services/monthly-budget-service.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { seedHistoricalSalary } from './support/historical-salary-fixture.js';

const path = '/api/v1/stats/spending-health';
const month = '2026-11';
const start = Date.parse('2026-11-01T00:00:00+08:00');
const day = 86_400_000;
const now = () => start + 35 * day;
const accountId = 'builtin-default-account';
const csrf = { 'x-requested-with': 'fetch' };
let db: Db;
let app: FastifyInstance;
let userId: string;
let cookie: string;
let bills: TransactionService;
const get = (url: string) => app.inject({ url, headers: { cookie } });
async function read(url = path + '?month=' + month) {
  const response = await get(url);
  expect(response.statusCode).toBe(200);
  return response.json();
}
function budget(key: string, totalCents: number, expectedRevision = 0) {
  return new MonthlyBudgetService(db, { now }).save({
    month: key,
    totalCents,
    expectedRevision,
    categories: [],
  });
}
function spend(amountCents: number, date: number, fields = {}) {
  return bills.create({
    accountId,
    categoryId: 'builtin-expense-food',
    type: 0,
    date,
    amountCents,
    ...fields,
  });
}
function refund(date: number, ids: string[]) {
  bills.create({
    accountId,
    type: 1,
    date,
    amountCents: 3000,
    categoryId: 'builtin-income-refund',
    isRefund: true,
    refundLinkedTxIds: ids,
  });
}

beforeEach(async () => {
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  bills = new TransactionService(db, { now });
  const config = loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    JIZHANG_USERNAME: 'fixture-user',
    JIZHANG_PASSWORD_HASH: 'example-placeholder',
    DATA_DIR: './data',
  });
  const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now });
  userId = await authService.setPassword('fixture-user', 'fixture-token');
  app = buildApp({ config, db, authService, secureCookies: false, now });
  const login = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    headers: csrf,
    payload: { username: 'fixture-user', password: 'fixture-token' },
  });
  const session = login.cookies[0]!;
  cookie = session.name + '=' + session.value;
});
afterEach(async () => {
  await app.close();
  db.close();
});

describe('personal spending health', () => {
  it('requires authentication and a single valid whole-ledger month up to the Beijing current month', async () => {
    const url = path + '?month=' + month;
    expect((await app.inject({ url })).statusCode).toBe(401);
    for (const query of [
      '',
      '?month=1999-12',
      '?month=2026-00',
      '?month=2027-01',
      '?month=2026-1',
      '?month=2026-11&month=2026-11',
      '?month=2026-11&accountId=other',
      '?month=2026-11&userId=other',
    ]) {
      expect((await get(path + query)).statusCode, query).toBe(400);
    }
    expect((await get(url)).headers['cache-control']).toBe('no-store');
    expect((await read(path + '?month=2000-01')).points).toHaveLength(1);
    expect((await read(path + '?month=2026-01')).points[0].month).toBe('2025-08');
  });

  it('anchors six months on the selection, matches monthly sources and keeps all reads side-effect free', async () => {
    seedHistoricalSalary(db, { date: start, amountCents: 700000, accountId });
    spend(100000, start, { type: 1, categoryId: 'builtin-income-salary' });
    const first = spend(6000, start + day, { note: 'fixture-private-note' });
    const second = spend(4000, start + day);
    refund(start + 2 * day, [first.id, second.id]);
    const limit = budget(month, 9000);
    const report = await read('/api/v1/stats/monthly-report?month=' + month);
    const before = db.prepare('SELECT total_changes() AS count').get();
    const result = await read();
    expect(await read()).toEqual(result);
    expect(db.prepare('SELECT total_changes() AS count').get()).toEqual(before);
    expect(JSON.stringify(result)).not.toContain('fixture-private-note');
    expect(result).toMatchObject({
      month,
      userId,
      timeZone: 'Asia/Shanghai',
      calculatedAt: now(),
      basis: 'current-ledger-current-scope',
      liabilitiesComplete: false,
    });
    expect(result.points).toHaveLength(6);
    expect(result.points[0].month).toBe('2026-06');
    const point = result.points.at(-1);
    expect(point).toMatchObject({
      month,
      from: start,
      to: start + 30 * day,
      closed: true,
      incomeCents: 803000,
      expenseCents: 10000,
      refundIncomeCents: 3000,
      surplusCents: 793000,
      activeDays: 3,
      surplusBps: 9875,
      surplusChangeBps: null,
      budget: { limitCents: 9000, remainingCents: -1000, usageBps: 11111 },
      budgetChangeBps: null,
    });
    expect(point.surplusCents).toBe(report.summary.surplusCents);
    expect(point.budget.usageBps).toBe(limit.usageBps);
    expect(point.expenseCents).toBe(report.budget.usedCents);
    expect((await read('/api/v1/accounts/balances')).totalBalanceCents).toBe(793000);
  });

  it('keeps empty, zero-limit, zero-income and refund-only months distinct at midnight', async () => {
    const first = spend(10000, start - 1);
    refund(start, [first.id]);
    budget('2026-10', 0);
    const result = await read();
    expect(result.points.at(-3)).toMatchObject({ activeDays: 0, surplusBps: null, budget: null });
    expect(result.points.at(-2)).toMatchObject({
      incomeCents: 0,
      expenseCents: 10000,
      surplusBps: null,
      budget: { limitCents: 0, usageBps: null, remainingCents: -10000 },
    });
    expect(result.points.at(-1)).toMatchObject({
      incomeCents: 3000,
      expenseCents: 0,
      surplusBps: null,
      budget: null,
      liabilities: { openingCents: 10000, closingCents: 7000, changeCents: -3000 },
    });
  });

  it('compares adjacent closed months only and recalculates both endpoints after edits', async () => {
    for (const date of [start - 10 * day, start]) {
      seedHistoricalSalary(db, { date, amountCents: 10000, accountId });
      spend(8000, date + day);
    }
    const extra = spend(3000, start + day * 2);
    budget('2026-10', 20000);
    budget(month, 10000);
    const latest = async () => (await read()).points.at(-1);
    expect(await latest()).toMatchObject({
      surplusBps: -1000,
      surplusChangeBps: -3000,
      budgetChangeBps: 7000,
      liabilities: { openingCents: 0, closingCents: 0 },
    });
    db.prepare('UPDATE transactions SET deleted=1 WHERE id=?').run(extra.id);
    budget(month, 20000, 1);
    expect(await latest()).toMatchObject({
      surplusBps: 2000,
      surplusChangeBps: 0,
      budgetChangeBps: 0,
    });
    db.prepare('UPDATE transactions SET deleted=0, date=? WHERE id=?').run(start - 1, extra.id);
    expect(await latest()).toMatchObject({
      surplusBps: 2000,
      surplusChangeBps: 3000,
      budgetChangeBps: -1500,
      liabilities: { openingCents: 1000, closingCents: 0 },
    });
  });

  it('reports all booked spending but only as-of liabilities in an unfinished month', async () => {
    spend(100, now());
    spend(900, now() + 1000);
    budget('2026-12', 2000);
    const current = (await read(path + '?month=2026-12')).points.at(-1);
    expect(current).toMatchObject({
      closed: false,
      expenseCents: 1000,
      budget: { usageBps: 5000 },
      surplusBps: null,
      budgetChangeBps: null,
      liabilities: { at: now(), changeCents: 100 },
    });
  });

  it('uses the current asset scope including disabled accounts, while budgets cover every account', async () => {
    const master = new MasterDataService(db, { now });
    const card = master.createAccount({
      name: 'fixture-card',
      type: 2,
      initialBalanceCents: -3000,
    });
    const excluded = master.createAccount({
      name: 'fixture-other',
      type: 1,
      includeInAssets: false,
    });
    spend(1200, start, { accountId: excluded.id });
    spend(400, start, { accountId: card.id });
    db.prepare('UPDATE accounts SET disabled=1 WHERE id=?').run(card.id);
    const original = (await read()).points.at(-1);
    expect(original).toMatchObject({
      expenseCents: 1600,
      liabilities: { openingCents: 3000, closingCents: 3400, changeCents: 400 },
    });
    db.prepare('UPDATE accounts SET include_in_assets=0').run();
    expect((await read()).points.at(-1)).toMatchObject({ expenseCents: 1600, liabilities: null });
  });

  it('traces loan principal and repayment transfers to asset history without counting them as consumption', async () => {
    const card = new MasterDataService(db, { now }).createAccount({
      name: 'fixture-card',
      type: 2,
      initialBalanceCents: -5000,
    });
    const loan = await app.inject({
      method: 'POST',
      url: '/api/v1/loans',
      headers: { cookie, ...csrf },
      payload: {
        operationId: randomUUID(),
        expectedUserId: userId,
        accountId,
        expectedAccountUpdatedAt: db
          .prepare('SELECT updated_at FROM accounts WHERE id=?')
          .pluck()
          .get(accountId),
        date: start,
        principalCents: 10000,
        direction: 'borrow',
        counterparty: '示例',
        dueDay: null,
      },
    });
    expect(loan.statusCode).toBe(201);
    const transfer = await app.inject({
      method: 'POST',
      url: '/api/v1/transfers',
      headers: { cookie, ...csrf },
      payload: {
        fromAccountId: accountId,
        toAccountId: card.id,
        amountCents: 2000,
        date: start + day,
        note: '',
      },
    });
    expect(transfer.statusCode).toBe(201);
    const history = await read('/api/v1/accounts/net-asset-history?months=1&endMonth=' + month);
    const result = (await read()).points.at(-1);
    expect(result).toMatchObject({
      incomeCents: 0,
      expenseCents: 0,
      activeDays: 0,
      liabilities: { openingCents: 5000, closingCents: 13000, changeCents: 8000 },
    });
    expect(result.liabilities.closingCents).toBe(history.closing.liabilitiesCents);
    expect(result.liabilities.openingCents).toBe(history.opening.liabilitiesCents);
  });
});
