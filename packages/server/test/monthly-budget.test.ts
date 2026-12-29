import Database from 'better-sqlite3';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { AuthService } from '../src/services/auth-service.js';
import { MonthlyBudgetService } from '../src/services/monthly-budget-service.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { RecurringService } from '../src/services/recurring-service.js';

let db: Db;
let now: number;
let budget: MonthlyBudgetService;
const FOOD = 'builtin-expense-food';
const ACCOUNT = 'builtin-default-account';
const month = '2026-09';
const payload = (changes: Record<string, unknown> = {}) => ({
  month, expectedRevision: 0, totalCents: 400_000, categories: [], payDay: null, ...changes,
});
function spend(amountCents: number, date = Date.UTC(2026, 8, 21)) {
  return new TransactionService(db, { now: () => now }).create({
    type: 0, amountCents, date, accountId: ACCOUNT, categoryId: FOOD,
  });
}

beforeEach(() => {
  now = Date.UTC(2026, 8, 21, 4);
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  budget = new MonthlyBudgetService(db, { now: () => now });
});
afterEach(() => { db.close(); });

describe('natural month budgets', () => {
  it('keeps reads pure and calculates the acceptance example from all expense facts', () => {
    spend(286_000);
    const before = db.prepare('SELECT COUNT(*) AS count FROM settings').get();
    expect(budget.get(month).configured).toBe(false);
    expect(db.prepare('SELECT COUNT(*) AS count FROM settings').get()).toEqual(before);
    const result = budget.save(payload({ categories: [{ categoryId: FOOD, limitCents: 300_000 }] }));
    expect(result).toMatchObject({ remainingCents: 114_000, usageBps: 7150, daysRemaining: 10, dailyAvailableCents: 11_400 });
    expect(result.categories[0]).toMatchObject({ usedCents: 286_000, remainingCents: 14_000 });
  });

  it('does not offset budget expense with same-month or cross-month shared refunds', () => {
    const first = spend(6000);
    const second = spend(4000);
    new TransactionService(db, { now: () => now }).create({
      type: 1, amountCents: 3000, date: now, categoryId: 'builtin-income-refund',
      accountId: ACCOUNT, isRefund: true, refundLinkedTxIds: [first.id, second.id],
    });
    expect(budget.save(payload())).toMatchObject({ usedCents: 10_000, refundIncomeCents: 3000 });
    now = Date.UTC(2026, 9, 21);
    new TransactionService(db, { now: () => now }).create({
      type: 1, amountCents: 1000, date: now, categoryId: 'builtin-income-refund',
      accountId: ACCOUNT, isRefund: true, refundLinkedTxIds: [first.id],
    });
    expect(budget.get('2026-10')).toMatchObject({ usedCents: 0, refundIncomeCents: 1000 });
    expect(budget.get(month).usedCents).toBe(10_000);
  });

  it('excludes soft deleted expenses and reads current facts after restoration', () => {
    const bill = spend(1200);
    budget.save(payload());
    db.prepare('UPDATE transactions SET deleted = 1 WHERE id = ?').run(bill.id);
    expect(budget.get(month).usedCents).toBe(0);
    db.prepare('UPDATE transactions SET deleted = 0 WHERE id = ?').run(bill.id);
    expect(budget.get(month).usedCents).toBe(1200);
  });

  it('supports zero and over-budget values without dividing by zero or negative daily suggestions', () => {
    expect(budget.save(payload({ totalCents: 0 }))).toMatchObject({ usageBps: null, dailyAvailableCents: 0, alerts: [] });
    spend(500);
    expect(budget.get(month)).toMatchObject({ remainingCents: -500, dailyAvailableCents: 0, alerts: [{ threshold: 100 }] });
  });

  it('uses Beijing month boundaries, leap days, and inclusive remaining days', () => {
    now = Date.UTC(2028, 1, 28, 16);
    expect(budget.get('2028-02')).toMatchObject({ daysRemaining: 1 });
    now = Date.UTC(2028, 1, 29, 16);
    expect(budget.get()).toMatchObject({ month: '2028-03', daysRemaining: 31 });
    expect(budget.get('2028-02')).toMatchObject({ daysRemaining: 0, dailyAvailableCents: 0 });
    expect(budget.get('2028-04').daysRemaining).toBe(30);
  });

  it('clamps payday to month-end and rolls past payday to the next month', () => {
    now = Date.UTC(2028, 1, 28, 4);
    expect(budget.save(payload({ month: '2028-02', payDay: 31 })).daysUntilPayDay).toBe(1);
    now = Date.UTC(2028, 1, 29, 4);
    expect(budget.get('2028-02').daysUntilPayDay).toBe(0);
    now = Date.UTC(2026, 8, 21, 4);
    expect(budget.save(payload({ payDay: 20 })).daysUntilPayDay).toBe(29);
  });

  it('prevents lost updates and keeps independent budgets per month', () => {
    budget.save(payload());
    expect(() => budget.save(payload({ totalCents: 1 }))).toThrow(/已变化/);
    expect(budget.save(payload({ expectedRevision: 1, totalCents: 100 }))).toMatchObject({ revision: 2, totalCents: 100 });
    expect(budget.get('2026-10')).toMatchObject({ revision: 0, configured: false });
  });

  it('returns stable reminder keys and a new key at the next threshold', () => {
    budget.save(payload({ totalCents: 10_000 }));
    spend(8000);
    const first = budget.get(month).alerts[0];
    expect(first?.threshold).toBe(80);
    expect(budget.get(month).alerts[0]?.id).toBe(first?.id);
    spend(2000);
    expect(budget.get(month).alerts[0]).toMatchObject({ threshold: 100 });
    expect(budget.get(month).alerts[0]?.id).not.toBe(first?.id);
  });

  it('rejects unsafe cents, invalid months, duplicate and overflowing category limits', () => {
    for (const totalCents of [-1, 0.1, Number.MAX_SAFE_INTEGER + 1, '100']) {
      expect(() => budget.save(payload({ totalCents }))).toThrow();
    }
    for (const invalid of ['2026-13', 'x', ['2026-09'], null]) expect(() => budget.get(invalid)).toThrow();
    expect(() => budget.save(payload({ categories: [{ categoryId: FOOD, limitCents: 400_001 }] }))).toThrow();
    expect(() => budget.save(payload({ categories: [{ categoryId: FOOD, limitCents: 1 }, { categoryId: FOOD, limitCents: 1 }] }))).toThrow();
    expect(() => budget.save(payload({ categories: [{ categoryId: 'builtin-income-refund', limitCents: 1 }] }))).toThrow();
  });

  it('requires authentication and CSRF for both new API routes', async () => {
    const config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', JIZHANG_USERNAME: 'fixture-user', JIZHANG_PASSWORD_HASH: 'example-placeholder', DATA_DIR: './data' });
    const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now: () => now });
    await authService.setPassword('fixture-user', 'fixture-token');
    const app = buildApp({ config, db, authService, secureCookies: false, now: () => now });
    try {
      for (const method of ['GET', 'PUT'] as const) {
        expect((await app.inject({ method, url: '/api/v1/budget/monthly', headers: { 'x-requested-with': 'fetch' }, ...(method === 'PUT' ? { payload: payload() } : {}) })).statusCode).toBe(401);
      }
      const login = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: { 'x-requested-with': 'fetch' }, payload: { username: 'fixture-user', password: 'fixture-token' } });
      const session = login.cookies[0];
      expect(session).toBeDefined();
      const headers = { cookie: session!.name + '=' + session!.value };
      expect((await app.inject({ method: 'PUT', url: '/api/v1/budget/monthly', headers, payload: payload() })).statusCode).toBe(403);
      const saved = await app.inject({ method: 'PUT', url: '/api/v1/budget/monthly', headers: { ...headers, 'x-requested-with': 'fetch' }, payload: payload() });
      expect(saved.statusCode).toBe(200);
      expect((await app.inject({ method: 'GET', url: '/api/v1/budget/monthly?month=2026-09&unknown=1', headers })).statusCode).toBe(400);
    } finally { await app.close(); }
  });
});

describe('recurring editor safeguards', () => {
  const ruleInput = () => ({ name: 'fixture-rule', type: 0, amountCents: 1000, categoryId: FOOD, accountId: ACCOUNT, frequency: 'monthly', anchorDate: Date.UTC(2026, 7, 31) });
  it('rejects invalid reference combinations before changing existing rules', () => {
    const service = new RecurringService(db, { now: () => now });
    const rule = service.createRule(ruleInput());
    expect(() => service.updateRule(rule.id, { type: 1 })).toThrow();
    expect(service.getRule(rule.id).type).toBe(0);
  });
  it('preserves the due cursor when editing unrelated fields', () => {
    const service = new RecurringService(db, { now: () => now });
    const rule = service.createRule(ruleInput());
    const updated = service.updateRule(rule.id, { ...ruleInput(), name: 'fixture-updated' });
    expect(updated.nextDueDate).toBe(rule.nextDueDate);
  });
  it('rejects unsafe amounts and fractional timestamps', () => {
    const service = new RecurringService(db, { now: () => now });
    expect(() => service.createRule({ ...ruleInput(), amountCents: Number.MAX_SAFE_INTEGER + 1 })).toThrow();
    expect(() => service.createRule({ ...ruleInput(), anchorDate: now + 0.1 })).toThrow();
  });
});
