import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { AuthService } from '../src/services/auth-service.js';
import { MonthlyBudgetService } from '../src/services/monthly-budget-service.js';
import { seedHistoricalSalary } from './support/historical-salary-fixture.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { TransferService } from '../src/services/transfer-service.js';

const path = '/api/v1/stats/monthly-report';
const ai = '/api/v1/ai/monthly-report';
const month = '2026-11';
const query = '?month=' + month;
const start = Date.parse('2026-11-01T00:00:00+08:00');
const day = 86_400_000;
const noon = start + day / 2;
const accountId = 'builtin-default-account';
const categoryId = 'builtin-expense-food';
const csrf = { 'x-requested-with': 'fetch' };
let db: Db;
let bills: TransactionService;
let app: FastifyInstance;
let cookie: string;
let userId: string;
let clock: number;
const now = () => clock;
let prompts: string[];
let provider: () => Response;
const answer = (picks: unknown) =>
  Response.json({ choices: [{ message: { content: JSON.stringify({ picks }) } }] });
const pick = 'expense';

function spend(amountCents: number, date: number, fields = {}) {
  return bills.create({ accountId, categoryId, type: 0, date, amountCents, ...fields });
}
const get = (url: string) => app.inject({ url, headers: { cookie } });
async function read(url = path + query) {
  const response = await get(url);
  expect(response.statusCode).toBe(200);
  return response.json();
}
function confirmation(report: { revision: string; accountId: string | null; month: string }) {
  return {
    revision: report.revision,
    expectedUserId: userId,
    month: report.month,
    ...(report.accountId ? { accountId: report.accountId } : {}),
  };
}
const post = (payload: Record<string, unknown>) =>
  app.inject({ method: 'POST', url: ai, headers: { cookie, ...csrf }, payload });

async function configure(overrides = {}) {
  const saved = await app.inject({
    method: 'PUT',
    url: '/api/v1/ai/config',
    headers: { cookie, ...csrf },
    payload: {
      enabled: true,
      mode: 'chat-completions',
      name: 'fixture',
      url: 'https://example.com/chat',
      model: 'example-placeholder',
      auth: { kind: 'none' },
      ...overrides,
    },
  });
  expect(saved.statusCode).toBe(200);
}
beforeEach(async () => {
  clock = start + 35 * day;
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
  prompts = [];
  provider = () => answer([pick]);
  const fetchImpl: typeof fetch = async (_, init) => {
    prompts.push(String(init?.body));
    return provider();
  };
  app = buildApp({ config, db, authService, secureCookies: false, now, fetchImpl });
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

function budget(totalCents: number, expectedRevision = 0, limitCents = totalCents) {
  return new MonthlyBudgetService(db, { now }).save({
    month,
    totalCents,
    expectedRevision,
    categories: [{ categoryId, limitCents }],
  });
}
function refund(amountCents: number, date: number, ids: string[]) {
  bills.create({
    accountId,
    categoryId: 'builtin-income-refund',
    date,
    type: 1,
    amountCents,
    isRefund: true,
    refundLinkedTxIds: ids,
  });
}
const balance = async () => (await read('/api/v1/accounts/balances')).totalBalanceCents;

describe('monthly report', () => {
  it('is available without AI, distinguishes empty and zero budgets and never evaluates an empty month', async () => {
    const empty = await read();
    expect(empty).toMatchObject({
      userId,
      month,
      accountId: null,
      activeDays: 0,
      peakDay: null,
      budget: null,
      categoryChanges: [],
      summary: { incomeCents: 0, expenseCents: 0 },
    });
    budget(0);
    const zero = await read();
    expect(zero.budget).toMatchObject({ limitCents: 0, usedCents: 0, remainingCents: 0 });
    expect((await post(confirmation(zero))).statusCode).toBe(400);
    spend(1, noon);
    const used = await read();
    expect(used.budget.remainingCents).toBe(-1);
    expect((await post(confirmation(used))).statusCode).toBe(503);
    expect((await read()).revision).toBe(used.revision);
    expect(prompts).toEqual([]);
  });
  it('matches statistics, the full daily review and monthly gross limits with shared refunds', async () => {
    seedHistoricalSalary(db, { date: start, amountCents: 700000, accountId });
    spend(100000, noon, { type: 1, categoryId: 'builtin-income-salary' });
    const a = spend(6000, noon),
      b = spend(4000, noon + day, { categoryId: 'builtin-expense-transport' });
    refund(3000, noon + 2 * day, [a.id, b.id]);
    const original = budget(9000, 0, 5000);
    const stats = await read('/api/v1/stats/report?kind=month&month=' + month);
    const report = await read();
    expect(report.summary).toEqual(stats.summary);
    expect(report).toMatchObject({
      activeDays: 3,
      peakDay: { day: '2026-11-01', expenseCents: 6000 },
      summary: {
        incomeCents: 803000,
        salaryIncomeCents: 800000,
        ordinaryIncomeCents: 0,
        expenseCents: 10000,
        netConsumptionCents: 7000,
        surplusCents: 793000,
      },
      budget: {
        limitCents: 9000,
        usedCents: original.usedCents,
        remainingCents: original.remainingCents,
        categories: [{ categoryId, usedCents: 6000, remainingCents: -1000 }],
      },
    });
    expect(await balance()).toBe(793000);
    expect(prompts).toEqual([]);
  });
  it('separates cross-month receipts and includes prior-only categories in the largest changes', async () => {
    const a = spend(10000, start - 1);
    refund(3000, start, [a.id]);
    const r = await read();
    expect(r).toMatchObject({
      activeDays: 1,
      peakDay: null,
      previous: { expenseCents: 10000 },
      summary: { incomeCents: 3000, expenseCents: 0, netConsumptionCents: -3000 },
      categoryChanges: [{ categoryId, previousCents: 10000, amountCents: 0, deltaCents: -10000 }],
    });
    expect((await read(path + '?month=2026-10')).summary.expenseCents).toBe(10000);
    for (const [i, id] of ['transport', 'housing', 'other', 'shopping'].entries())
      spend(1000 * (i + 1), noon, { categoryId: 'builtin-expense-' + id });
    expect((await read()).categoryChanges.map((v: { deltaCents: number }) => v.deltaCents)).toEqual(
      [-10000, 4000, 3000],
    );
  });
  it('reconciles a shared refund at Beijing New Year across accounts, budgets and annual reports without AI', async () => {
    const midnight = Date.parse('2026-01-01T00:00:00+08:00');
    const headers = { cookie, ...csrf };
    const bank = await app.inject({
      method: 'POST', url: '/api/v1/accounts', headers,
      payload: { name: '收款账户', type: 1, initialBalanceCents: 0 },
    });
    expect(bank.statusCode).toBe(201);
    const receivingId = bank.json().id;
    const first = spend(6000, midnight - 2);
    const second = spend(4000, midnight - 1);
    const received = await app.inject({
      method: 'POST', url: '/api/v1/transactions', headers,
      payload: {
        type: 1, accountId: receivingId, categoryId: 'builtin-income-refund', amountCents: 3000,
        date: midnight, isRefund: true, refundLinkedTxIds: [first.id, second.id],
      },
    });
    expect(received.statusCode).toBe(201);

    const december = path + '?month=2025-12';
    const january = path + '?month=2026-01';
    const before = await read(january);
    expect((await post(confirmation(before))).statusCode).toBe(503);
    expect(await read(january)).toEqual(before);
    for (const period of ['2025-12', '2026-01']) {
      const saved = await app.inject({
        method: 'PUT', url: '/api/v1/budget/monthly', headers,
        payload: { month: period, expectedRevision: 0, totalCents: 9000, categories: [] },
      });
      expect(saved.statusCode).toBe(200);
    }

    const spent = { expenseCents: 10000, incomeCents: 0, refundIncomeCents: 0, netConsumptionCents: 10000 };
    const refunded = { expenseCents: 0, incomeCents: 3000, refundIncomeCents: 3000, netConsumptionCents: -3000 };
    const calendar = '/api/v1/ledger-entries/daily-summary?timeZone=Asia/Shanghai';
    expect((await read(calendar + '&from=' + (midnight - 2) + '&to=' + (midnight + 1))).items).toEqual([
      { day: '2026-01-01', count: 1, incomeCents: 3000, expenseCents: 0 },
      { day: '2025-12-31', count: 2, incomeCents: 0, expenseCents: 10000 },
    ]);
    expect(await read(december)).toMatchObject({
      summary: spent, peakDay: { day: '2025-12-31', expenseCents: 10000 },
      budget: { usedCents: 10000, remainingCents: -1000 },
    });
    expect(await read(january)).toMatchObject({
      summary: refunded, previous: spent, peakDay: null, budget: { usedCents: 0, remainingCents: 9000 },
    });
    expect(await read(january + '&accountId=' + receivingId)).toMatchObject({ summary: refunded, budget: null });
    expect(await read(january + '&accountId=' + accountId)).toMatchObject({
      activeDays: 0, summary: { incomeCents: 0, expenseCents: 0 }, budget: null,
    });
    expect(await read('/api/v1/stats/report?kind=year&year=2025')).toMatchObject({
      summary: spent, annual: { recordedMonths: 1, comparable: false, netAssets: { changeCents: -10000 } },
    });
    expect(await read('/api/v1/stats/report?kind=year&year=2026')).toMatchObject({
      summary: refunded, annual: { recordedMonths: 1, comparable: false, netAssets: { changeCents: 3000 } },
    });
    const health = await read('/api/v1/stats/spending-health?month=2026-01');
    expect(health.points.slice(-2)).toMatchObject([
      { month: '2025-12', activeDays: 1, surplusBps: null, budget: { remainingCents: -1000 } },
      { month: '2026-01', activeDays: 1, surplusBps: null, budgetChangeBps: null, budget: { remainingCents: 9000 } },
    ]);
    const balances = await read('/api/v1/accounts/balances');
    expect(balances.totalBalanceCents).toBe(-7000);
    expect(balances.items).toEqual(expect.arrayContaining([
      expect.objectContaining({ accountId, balanceCents: -10000 }),
      expect.objectContaining({ accountId: receivingId, balanceCents: 3000 }),
    ]));
    expect(prompts).toEqual([]);
  });
  it('includes all dates and rows beyond one page and omits transfers and global budget on a single account', async () => {
    db.prepare('INSERT INTO accounts (id,name,type,updated_at) VALUES (?,?,1,?)').run(
      'other+cash',
      '其他',
      now(),
    );
    new TransferService(db, { now }).create({
      fromAccountId: accountId,
      toAccountId: 'other+cash',
      date: noon,
      amountCents: 1000,
    });
    for (let i = 0; i < 205; i++) spend(1, noon + day, { accountId: 'other+cash' });
    spend(205, start + 30 * day - 1, { accountId: 'other+cash' });
    spend(501, noon);
    budget(800);
    const report = await read(path + query + '&accountId=other%2Bcash');
    expect(report).toMatchObject({
      accountId: 'other+cash',
      summary: { expenseCount: 206, expenseCents: 410, incomeCents: 0 },
      activeDays: 2,
      peakDay: { day: '2026-11-02', expenseCents: 205 },
      budget: null,
    });
    expect((await read()).budget.usedCents).toBe(911);
  });
  it('rebuilds on historical edits, trash, restore and budget revisions without writing or calling AI', async () => {
    const a = spend(100, noon);
    const before = await read();
    clock += 1000;
    expect((await read()).revision).toBe(before.revision);
    bills.update(a.id, { amountCents: 350 });
    const after = await read();
    expect(after.summary.expenseCents).toBe(350);
    expect(after.revision).not.toBe(before.revision);
    bills.softDelete(a.id);
    expect((await read()).activeDays).toBe(0);
    bills.restore(a.id);
    budget(200);
    const changed = await read();
    budget(500, 1);
    const snapshot = db.serialize();
    for (const report of [before, after, changed])
      expect((await post(confirmation(report))).statusCode).toBe(409);
    expect((await read()).budget.remainingCents).toBe(150);
    expect(prompts).toEqual([]);
    expect(db.serialize().equals(snapshot)).toBe(true);
  });
  it('requires authentication, CSRF, an exact scoped month and server version', async () => {
    expect((await app.inject({ url: path + query })).statusCode).toBe(401);
    expect(
      (await app.inject({ method: 'POST', url: ai, headers: { cookie }, payload: {} })).statusCode,
    ).toBe(403);
    for (const suffix of [
      '',
      '?month=2026-13',
      query + '&month=2026-11',
      query + '&accountId=',
      query + '&kind=year',
      query + '&userId=x',
    ]) {
      expect((await get(path + suffix)).statusCode).toBe(400);
    }
    spend(300, noon);
    const confirm = confirmation(await read());
    expect((await post({ ...confirm, expectedUserId: 'other' })).statusCode).toBe(409);
    expect((await post({ ...confirm, accountId })).statusCode).toBe(409);
    expect((await post({ ...confirm, month: '2026-10' })).statusCode).toBe(409);
    expect((await post({ ...confirm, summary: {} })).statusCode).toBe(400);
    expect((await post({ ...confirm, revision: '' })).statusCode).toBe(400);
    expect(prompts).toEqual([]);
  });
});

describe('optional monthly highlights', () => {
  it('sends only anonymous evidence, returns selected keys, and repeated generation cannot write', async () => {
    await configure();
    spend(200, start - 1);
    spend(700, noon, { note: '明细里的备注' });
    budget(600);
    const report = await read();
    const snapshot = db.serialize();
    provider = () => answer(['budget', 'category0', 'peak']);
    for (let i = 0; i < 2; i++) {
      const response = await post(confirmation(report));
      expect(response.statusCode).toBe(200);
      expect(response.headers['cache-control']).toBe('no-store');
      expect(response.json()).toEqual({
        userId,
        revision: report.revision,
        picks: ['budget', 'category0', 'peak'],
      });
    }
    expect(prompts).toHaveLength(2);
    const prompt = JSON.parse(prompts[0]!).messages[0].content;
    expect(prompt).toContain('"deltaCents":500');
    expect(prompt).toContain('"remainingCents":-100');
    for (const text of [
      userId,
      report.revision,
      '明细里的备注',
      accountId,
      categoryId,
      '餐饮',
      '2026-11-01',
    ])
      expect(prompt).not.toContain(text);
    expect(db.serialize().equals(snapshot)).toBe(true);
    expect(await balance()).toBe(-900);
  });
  it('rejects extra prose, unknown, unavailable, duplicate and excessive picks and keeps the base report', async () => {
    await configure();
    spend(600, noon);
    const report = await read();
    for (const choices of [
      [],
      ['expense', 'expense'],
      ['budget'],
      ['refund'],
      ['category0'],
      ['constructor'],
      ['peak', 'expense', 'surplus', 'income'],
      [{}],
    ]) {
      provider = () => answer(choices);
      expect((await post(confirmation(report))).statusCode).toBe(502);
    }
    provider = () =>
      Response.json({
        choices: [
          {
            message: {
              content: JSON.stringify({ picks: ['expense'], text: 'example-placeholder' }),
            },
          },
        ],
      });
    expect((await post(confirmation(report))).statusCode).toBe(502);
    provider = () => new Response('example-placeholder', { status: 503 });
    const failure = await post(confirmation(report));
    expect(failure.statusCode).toBe(502);
    expect(failure.body).not.toContain('example-placeholder');
    expect(await read()).toEqual(report);
  });
  it('discards in-flight selection after an edit to the previous month or a budget change', async () => {
    await configure();
    const a = spend(700, start - 1);
    spend(100, noon);
    provider = () => {
      bills.update(a.id, { amountCents: 600 });
      return answer([pick]);
    };
    expect((await post(confirmation(await read()))).statusCode).toBe(409);
    provider = () => {
      budget(0);
      return answer([pick]);
    };
    expect((await post(confirmation(await read()))).statusCode).toBe(409);
    expect(prompts).toHaveLength(2);
  });
  it('supports custom input and facts, blocks empty templates and URL disclosure', async () => {
    spend(350, noon);
    const req = confirmation(await read());
    const custom = { mode: 'custom', responsePath: 'result', bodyTemplate: '{"q":"{{input}}"}' };
    provider = () => Response.json({ result: { picks: [pick] } });
    for (const bodyTemplate of [custom.bodyTemplate, '{"q":{{facts}}}']) {
      await configure({ ...custom, bodyTemplate });
      expect((await post(req)).statusCode).toBe(200);
      expect(JSON.stringify(JSON.parse(prompts.at(-1)!).q)).toContain('350');
    }
    for (const bad of [
      { method: 'GET' },
      { url: 'https://example.com/?data={{facts}}' },
      { bodyTemplate: '{"q":"{{model}}"}' },
    ]) {
      await configure({ ...custom, ...bad });
      expect((await post(req)).statusCode).toBe(400);
    }
    expect(prompts).toHaveLength(2);
  });
  it('marks open months without sending partial changes, blocks future months and expires confirmations at Beijing midnight', async () => {
    await configure();
    spend(100, start + day * 30);
    spend(400, noon);
    const report = await read(path + '?month=2026-12');
    expect(report).toMatchObject({ comparable: false, categoryChanges: [] });
    expect(report.phase).toBe('open');
    const body = confirmation(report);
    expect((await post(body)).statusCode).toBe(200);
    expect(prompts[0]).not.toContain('category0');
    expect(prompts[0]).not.toContain('deltaCents');
    const future = await read(path + '?month=2027-01');
    expect(future.phase).toBe('future');
    expect((await post(confirmation(future))).statusCode).toBe(400);
    clock = Date.parse('2027-01-01T00:00:00+08:00');
    expect((await post(body)).statusCode).toBe(409);
  });
  it('includes standalone income without any transaction and skips comparisons when one month is empty', async () => {
    seedHistoricalSalary(db, { amountCents: 1000, date: noon, accountId });
    const income = await read();
    expect(income).toMatchObject({
      activeDays: 1,
      peakDay: null,
      comparable: false,
      categoryChanges: [],
      summary: { incomeCents: 1000, salaryIncomeCents: 1000, incomeCount: 0, expenseCents: 0 },
    });
    spend(1200, start - 1);
    expect(await read()).toMatchObject({
      comparable: true,
      changes: { surplus: { deltaCents: 2200 } },
    });
  });

  it('rejects unsafe cents and handles the maximum even when a budget percentage would overflow', async () => {
    budget(1);
    const row = spend(1, noon);
    db.prepare('UPDATE transactions SET amount_cents=? WHERE id=?').run(
      Number.MAX_SAFE_INTEGER,
      row.id,
    );
    expect((await read()).budget.remainingCents).toBe(1 - Number.MAX_SAFE_INTEGER);
    spend(1, start);
    expect((await get(path + query)).statusCode).toBe(400);
  });
});
