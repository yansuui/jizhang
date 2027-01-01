import { randomUUID } from 'node:crypto';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { BudgetSuggestionService } from '../src/services/budget-suggestion-service.js';
import { AuthService } from '../src/services/auth-service.js';
import { FinancialGoalsService } from '../src/services/financial-goals-service.js';
import { MonthlyBudgetService } from '../src/services/monthly-budget-service.js';
import { RecurringService } from '../src/services/recurring-service.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { seedHistoricalSalary } from './support/historical-salary-fixture.js';

const url = '/api/v1/budget/suggestions';
const ai = '/api/v1/ai/budget-suggestions';
const month = '2026-11';
const at = (day: string) => Date.parse(day + 'T12:00:00+08:00');
const accountId = 'builtin-default-account';
const categoryId = 'builtin-expense-food';
const csrf = { 'x-requested-with': 'fetch' };
const categories = [{ categoryId, limitCents: 16000 }];
let clock: number;
const now = () => clock;
let db: Db;
let app: FastifyInstance;
let bills: TransactionService;
let budget: MonthlyBudgetService;
let rules: RecurringService;
let cookie: string;
let user: string;
let prompts: string[];
let reply: () => unknown;

const get = (path = url) => app.inject({ url: path, headers: { cookie } });
const put = (payload: Record<string, unknown>) =>
  app.inject({ method: 'PUT', url, headers: { cookie, ...csrf }, payload });
const post = (payload: Record<string, unknown>) =>
  app.inject({ method: 'POST', url: ai, headers: { cookie, ...csrf }, payload });
const count = () => db.prepare('SELECT count(*) FROM financial_operations').pluck().get();
const balance = async () => (await get('/api/v1/accounts/balances')).json().totalBalanceCents;
const changes = () => db.prepare('SELECT total_changes()').pluck().get();
const spend = (amountCents: number, date = clock) =>
  bills.create({ type: 0, amountCents, categoryId, accountId, date, note: 'fixture-note' });
const save = (expectedRevision = 0) =>
  budget.save({ month, totalCents: 50000, categories, payDay: 15, expectedRevision });
const target = (targetCents: number) =>
  new FinancialGoalsService(db, { now, actorId: user }).putTarget({
    operationId: randomUUID(),
    expectedUserId: user,
    expectedRevision: 0,
    openingCents: 10000,
    openingAt: clock,
    targetCents,
    dueDay: '2026-12-31',
    reminderDays: null,
  });
function history() {
  for (const [day, amount] of [
    ['2026-08-31', 20000],
    ['2026-09-01', 25000],
    ['2026-10-01', 45000],
  ] as const) {
    seedHistoricalSalary(db, { date: at(day), amountCents: 40000, accountId });
    spend(amount, at(day));
  }
}
function rule(day: string, amountCents: number) {
  return rules.createRule({
    type: 0,
    name: 'fixture-rule',
    accountId,
    categoryId,
    amountCents,
    frequency: 'monthly',
    anchorDate: at(day),
  });
}
async function read() {
  const result = await get();
  expect(result.statusCode).toBe(200);
  expect(result.headers['cache-control']).toBe('no-store');
  return result.json();
}
const scope = (revision: string) => ({ month, revision, expectedUserId: user });
const confirmation = (revision: string) => ({
  operationId: randomUUID(),
  ...scope(revision),
  expectedRevision: 1,
  categoryTotalCents: 16000,
  choice: 'mean',
  totalCents: 30000,
});
async function configure(extra = {}) {
  const result = await app.inject({
    method: 'PUT',
    url: '/api/v1/ai/config',
    headers: { cookie, ...csrf },
    payload: {
      enabled: true,
      name: 'fixture',
      mode: 'chat-completions',
      model: 'example-placeholder',
      auth: { kind: 'none' },
      url: 'https://example.com/chat',
      ...extra,
    },
  });
  expect(result.statusCode).toBe(200);
}

beforeEach(async () => {
  clock = at('2026-11-15');
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  bills = new TransactionService(db, { now });
  budget = new MonthlyBudgetService(db, { now });
  rules = new RecurringService(db, { now });
  const config = loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    JIZHANG_USERNAME: 'fixture-user',
    JIZHANG_PASSWORD_HASH: 'example-placeholder',
    DATA_DIR: './data',
  });
  const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now });
  user = await authService.setPassword('fixture-user', 'fixture-token');
  prompts = [];
  reply = () => ({ choice: 'median', focus: 'history' });
  const fetchImpl: typeof fetch = async (_, init) => {
    prompts.push(String(init?.body));
    return Response.json({ choices: [{ message: { content: JSON.stringify(reply()) } }] });
  };
  app = buildApp({ db, config, authService, now, secureCookies: false, fetchImpl });
  const response = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    headers: csrf,
    payload: { username: 'fixture-user', password: 'fixture-token' },
  });
  const session = response.cookies[0]!;
  cookie = session.name + '=' + session.value;
});
afterEach(async () => {
  await app.close();
  db.close();
});

describe('monthly budget suggestions', () => {
  it('reads only, including cancellation after viewing the options', async () => {
    history();
    save();
    target(34001);
    const before = changes();
    const page = await read();
    expect(page).toMatchObject({
      userId: user,
      month,
      budgetRevision: 1,
      totalCents: 50000,
      categoryTotalCents: 16000,
      averageIncomeCents: 40000,
      goal: { gapCents: 24001, months: 2, monthlyCents: 12001 },
      options: [
        { choice: 'mean', referenceCents: 30000, totalCents: 27999 },
        { choice: 'median', referenceCents: 25000, totalCents: 25000 },
      ],
    });
    clock += 1;
    expect(await read()).toEqual(page);
    expect(changes()).toBe(before);
    expect(prompts).toEqual([]);
    expect(count()).toBe(0);
  });
  it('rechecks the budget version even after saving identical settings', async () => {
    history();
    save();
    const request = confirmation((await read()).revision);
    save(1);
    expect((await put(request)).statusCode).toBe(409);
    expect(budget.get().revision).toBe(2);
    expect(count()).toBe(0);
  });
  it('rejects a different total, category sum, user, option, version or month and disallows arbitrary fields', async () => {
    history();
    save();
    const request = confirmation((await read()).revision);
    for (const edit of [
      { totalCents: 30001 },
      { categoryTotalCents: 0 },
      { expectedUserId: 'other' },
      { expectedRevision: 2 },
      { choice: 'median' },
      { month: '2026-12' },
    ]) {
      expect((await put({ ...request, ...edit })).statusCode).toBe(409);
    }
    for (const edit of [
      { categories: [] },
      { totalCents: 1.5 },
      { operationId: 'invalid' },
      { choice: 'arbitrary' },
    ]) {
      expect((await put({ ...request, ...edit })).statusCode).toBe(400);
    }
    expect(count()).toBe(0);
    expect(budget.get().revision).toBe(1);
  });
  it('commits once, preserves category limits and payday and replays the same receipt after further changes', async () => {
    history();
    save();
    const before = await balance();
    const request = confirmation((await read()).revision);
    const [a, b] = await Promise.all([put(request), put(request)]);
    expect(a.statusCode).toBe(200);
    expect(a.json()).toEqual({ request, revision: 2 });
    expect(b.json()).toEqual(a.json());
    expect((await put({ ...request, operationId: randomUUID() })).statusCode).toBe(409);
    expect((await put({ ...request, totalCents: 32000 })).statusCode).toBe(409);
    expect(budget.get()).toMatchObject({ revision: 2, totalCents: 30000, categories, payDay: 15 });
    expect(await balance()).toBe(before);
    expect(count()).toBe(1);
    save(2);
    expect((await put(request)).json()).toEqual(a.json());
    expect(
      (await get('/api/v1/financial-planning/operations/' + request.operationId)).json().response,
    ).toEqual(a.json());
    expect(budget.get().revision).toBe(3);
  });
  it('keeps gaps in history visible, rejects AI with no choices and distinguishes zero from unset', async () => {
    spend(10000, at('2026-10-01'));
    const page = await read();
    expect(page.options).toEqual([]);
    expect(page.budgetRevision).toBe(0);
    expect((await post(scope(page.revision))).statusCode).toBe(400);
    budget.save({ month, expectedRevision: 0, totalCents: 0, categories: [] });
    expect(await read()).toMatchObject({ totalCents: 0, budgetRevision: 1, options: [] });
    expect(prompts).toEqual([]);
  });
  it('uses gross expenses and excludes refund income, even when a refund crosses months', async () => {
    history();
    const bill = spend(3000, at('2026-09-30'));
    bills.create({
      accountId,
      categoryId: 'builtin-income-refund',
      date: at('2026-10-01'),
      type: 1,
      amountCents: 1000,
      isRefund: true,
      refundLinkedTxIds: [bill.id],
    });
    expect(
      (await read()).history.map((item: { expenseCents: number }) => item.expenseCents),
    ).toEqual([20000, 28000, 45000]);
    expect((await read()).averageIncomeCents).toBe(40000);
  });
  it('replaces confirmed estimates with actuals and excludes ignored items, retaining pending and future costs', async () => {
    history();
    rule('2026-11-03', 3000);
    rule('2026-11-05', 5000);
    rule('2026-11-08', 9000);
    rule('2026-10-23', 4000);
    rules.generateDue();
    const items = rules.listPending();
    rules.ignoreOccurrence(items.find((item) => item.amountCents === 9000)!.id);
    const id = rules.confirmOccurrence(items.find((item) => item.amountCents === 3000)!.id)
      .transaction.id;
    bills.update(id, { amountCents: 3250 });
    spend(5000, at('2026-11-05')); // an unlinked import may already cover the pending charge
    const before = changes();
    expect(await read()).toMatchObject({
      usedCents: 8250,
      fixedCents: 12250,
      floorCents: 12250,
      fixed: { actualCents: 3250, pendingCents: 5000, ungeneratedCents: 4000, reviewCount: 0 },
    });
    expect(changes()).toBe(before);
    bills.update(id, { date: at('2026-10-31') });
    expect(await read()).toMatchObject({
      usedCents: 5000,
      fixedCents: 9000,
      fixed: { actualCents: 0 },
    });
  });
  it('expires after a historical correction, a charge, a rule or a goal changes even if the chosen amount remains the same', async () => {
    history();
    save();
    for (const change of [
      () => spend(1, at('2026-08-01')),
      () => spend(1),
      () => rule('2026-10-30', 3000),
      () => target(11000),
    ]) {
      const page = await read();
      change();
      expect((await put(confirmation(page.revision))).statusCode).toBe(409);
      expect((await post(scope(page.revision))).statusCode).toBe(409);
    }
    expect(count()).toBe(0);
    expect(prompts).toEqual([]);
  });
  it('expires at the Beijing month boundary and never moves a confirmation into another month', () => {
    history();
    save();
    clock = Date.parse('2026-11-30T23:59:59.999+08:00');
    const service = new BudgetSuggestionService(db, user, now);
    const page = service.read();
    expect(page.month).toBe('2026-11');
    clock++;
    expect(service.read().month).toBe('2026-12');
    expect(() => service.apply(confirmation(page.revision))).toThrow(/已变化/);
    expect(budget.get('2026-11').revision).toBe(1);
    expect(budget.get('2026-12').revision).toBe(0);
    expect(count()).toBe(0);
  });
  it('keeps the target through its entire Beijing due day and discards the previous cap', () => {
    history();
    save();
    const progress = new FinancialGoalsService(db, { now, actorId: user });
    progress.putTarget({
      operationId: randomUUID(),
      expectedUserId: user,
      expectedRevision: 0,
      openingCents: 0,
      openingAt: clock,
      targetCents: 12001,
      dueDay: '2026-11-15',
      reminderDays: null,
    });
    const service = new BudgetSuggestionService(db, user, now);
    clock = Date.parse('2026-11-15T15:59:59.999Z');
    const page = service.read();
    expect(page).toMatchObject({ asOfDay: '2026-11-15', goalCapCents: 27999, goal: { months: 1 } });
    clock++;
    expect(service.read()).toMatchObject({
      asOfDay: '2026-11-16',
      goalCapCents: null,
      goal: { overdue: true },
    });
    expect(() => service.apply({ ...confirmation(page.revision), totalCents: 27999 })).toThrow(
      /已变化/,
    );
    expect(count()).toBe(0);
  });
  it('ignores unrelated investment references, but a manual deposit invalidates an active goal preview', async () => {
    history();
    save();
    target(34001);
    const page = await read();
    const progress = new FinancialGoalsService(db, { now, actorId: user });
    progress.putOpening({
      operationId: randomUUID(),
      expectedRevision: 1,
      goal: 'investment',
      openingAt: clock,
      openingCents: 95000,
    });
    expect((await read()).revision).toBe(page.revision);
    progress.createEntry({
      operationId: randomUUID(),
      expectedRevision: 2,
      goal: 'reserve',
      amountCents: 4000,
      kind: 'deposit',
      date: clock,
      note: '',
    });
    expect((await put({ ...confirmation(page.revision), totalCents: 27999 })).statusCode).toBe(409);
    const newPage = await read();
    expect(newPage.goal).toMatchObject({ gapCents: 20001, monthlyCents: 10001 });
    expect(newPage.options[0].totalCents).toBe(29999);
    expect(count()).toBe(0);
  });
  it('rejects a no-op budget before incrementing its revision or consuming the attempt', async () => {
    history();
    budget.save({ month, totalCents: 30000, categories, expectedRevision: 0 });
    const page = await read();
    expect((await put(confirmation(page.revision))).statusCode).toBe(400);
    expect(count()).toBe(0);
    expect(budget.get().revision).toBe(1);
  });
  it('rolls back the budget with the receipt and permits the original attempt after rollback', async () => {
    history();
    save();
    const req = confirmation((await read()).revision);
    db.exec(
      "CREATE TRIGGER block_receipt BEFORE INSERT ON financial_operations BEGIN SELECT RAISE(ABORT, 'fixture'); END",
    );
    expect((await put(req)).statusCode).toBe(500);
    expect(count()).toBe(0);
    expect(budget.get().revision).toBe(1);
    db.exec('DROP TRIGGER block_receipt');
    expect((await put(req)).statusCode).toBe(200);
  });
  it('offers a read-only AI recommendation without notes, goal dates, ledger identifiers or category names', async () => {
    history();
    save();
    rule('2026-10-30', 1500);
    target(11000);
    const page = await read();
    expect((await post(scope(page.revision))).statusCode).toBe(503);
    await configure();
    const state = db.serialize();
    const response = await post(scope(page.revision));
    expect(response.statusCode).toBe(200);
    expect(response.json()).toEqual({
      userId: user,
      revision: page.revision,
      choice: 'median',
      focus: 'history',
    });
    for (const secret of [
      user,
      page.revision,
      categoryId,
      accountId,
      '餐饮',
      'fixture-rule',
      'fixture-note',
      '2026-12-31',
    ]) {
      expect(prompts[0]).not.toContain(secret);
    }
    expect(JSON.parse(prompts[0]!).messages[0].content).toContain('"goalCapCents":39500');
    expect(db.serialize().equals(state)).toBe(true);
    expect(prompts).toHaveLength(1);
  });
  it('discards unverified model fields, unavailable evidence and responses for a stale version', async () => {
    history();
    await configure();
    const req = scope((await read()).revision);
    for (const value of [
      { choice: 'mean', focus: 'fixed' },
      { choice: 'other', focus: 'history' },
      { choice: 'median', focus: 'history', totalCents: 0 },
      null,
      'irrelevant',
    ]) {
      reply = () => value;
      expect((await post(req)).statusCode).toBe(502);
    }
    reply = () => {
      spend(1);
      return { choice: 'mean', focus: 'history' };
    };
    expect((await post(req)).statusCode).toBe(409);
    expect(budget.get().revision).toBe(0);
    expect(count()).toBe(0);
  });
  it('prevents custom aggregate disclosure in URLs and refuses templates missing the summary', async () => {
    history();
    const req = scope((await read()).revision);
    const custom = {
      mode: 'custom',
      responsePath: 'choices[0].message.content',
      bodyTemplate: '{"q":"{{input}}","date":"{{today}}"}',
    };
    await configure(custom);
    expect((await post(req)).statusCode).toBe(200);
    expect(prompts[0]).toContain('45000');
    expect(JSON.parse(prompts[0]!).date).toBe('2026-11-15');
    for (const edit of [
      { method: 'GET' },
      { url: 'https://example.com/?q={{facts}}' },
      { bodyTemplate: '{"q":"{{model}}"}' },
    ]) {
      await configure({ ...custom, ...edit });
      expect((await post(req)).statusCode).toBe(400);
    }
    expect(prompts).toHaveLength(1);
  });
  it('requires authentication and CSRF and rejects alternate ledger scopes', async () => {
    expect((await app.inject({ url })).statusCode).toBe(401);
    for (const [method, path] of [
      ['POST', ai],
      ['PUT', url],
    ] as const) {
      expect(
        (await app.inject({ method, url: path, headers: { cookie }, payload: {} })).statusCode,
      ).toBe(403);
      expect((await app.inject({ method, url: path, headers: csrf, payload: {} })).statusCode).toBe(
        401,
      );
    }
    expect((await get(url + '?month=2026-10')).statusCode).toBe(400);
    expect((await get(url + '?accountId=other')).statusCode).toBe(400);
  });
});
