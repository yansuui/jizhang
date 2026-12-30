import { randomUUID } from 'node:crypto';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { AccountBalanceService } from '../src/services/account-balance-service.js';
import { AuthService } from '../src/services/auth-service.js';
import { CreditCardService } from '../src/services/credit-card-service.js';
import { MasterDataService } from '../src/services/master-data-service.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { TransferService } from '../src/services/transfer-service.js';

const cash = 'builtin-default-account';
const at = (day: string) => Date.parse(day + 'T12:00:00+08:00');
const list = '/api/v1/accounts/credit-cards';
const days = { statementDay: 25, dueDay: 10, reminderDays: 3 };
let now: number;
let db: Db;
let app: FastifyInstance;
let session: string;
let account: ReturnType<MasterDataService['createAccount']>;
let bills: TransactionService;
let transfers: TransferService;
let master: MasterDataService;

const path = () => '/api/v1/accounts/' + account.id + '/credit-card';
const payload = () => ({ ...days, expectedRevision: 0, expectedUpdatedAt: account.updatedAt });
const get = (suffix = '') => app.inject({ method: 'GET', url: list + suffix, headers: { cookie: session } });
const save = (fields: Record<string, unknown> = {}, url = path()) => app.inject({
  method: 'PUT', url, headers: { cookie: session, 'x-requested-with': 'fetch' }, payload: { ...payload(), ...fields },
});
const spend = (amountCents: number, day = '2026-09-25') => bills.create({
  type: 0, amountCents, date: at(day), accountId: account.id, categoryId: 'builtin-expense-food',
});

beforeEach(async () => {
  now = at('2026-10-08');
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  const clock = { now: () => now };
  master = new MasterDataService(db, clock);
  bills = new TransactionService(db, clock);
  transfers = new TransferService(db, clock);
  account = master.createAccount({ name: '示例卡', type: 2, initialBalanceCents: 0 });
  const config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', JIZHANG_USERNAME: 'fixture-user',
    JIZHANG_PASSWORD_HASH: 'example-placeholder', DATA_DIR: './data' });
  const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, ...clock });
  await authService.setPassword('fixture-user', 'fixture-token');
  app = buildApp({ config, db, authService, secureCookies: false, ...clock });
  const login = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: { 'x-requested-with': 'fetch' },
    payload: { username: 'fixture-user', password: 'fixture-token' } });
  const cookie = login.cookies[0]!;
  session = cookie.name + '=' + cookie.value;
});
afterEach(async () => { await app.close(); db.close(); });

describe('credit card statements', () => {
  it('starts unconfigured, persists only preferences and leaves existing account versions and balances alone', async () => {
    const initial = await get();
    expect(initial.statusCode).toBe(200);
    expect(initial.json().items).toMatchObject([{ accountId: account.id, revision: 0, settings: null, summary: null }]);
    const before = new AccountBalanceService(db).balances();
    const result = await save();
    expect(result.statusCode).toBe(200);
    expect(result.json()).toMatchObject({ accountId: account.id, revision: 1, settings: days,
      summary: { statements: [], dueCents: 0, unbilledCents: 0, reminder: null } });
    expect((await get('?accountId=' + account.id)).json().items).toEqual([result.json()]);
    expect(new AccountBalanceService(db).balances()).toEqual(before);
    expect(db.prepare('SELECT count(*) FROM transactions').pluck().get()).toBe(0);
    expect(transfers.list().total).toBe(0);
  });

  it('counts purchases once and partial repayment as one idempotent transfer even with a shared refund', async () => {
    const first = spend(6000);
    const second = spend(4000);
    spend(2000, '2026-09-26');
    bills.create({ type: 1, isRefund: true, date: at('2026-10-01'), accountId: account.id, amountCents: 3000,
      categoryId: 'builtin-income-refund', refundLinkedTxIds: [first.id, second.id] });
    const request = { operationId: randomUUID(), fromAccountId: cash, toAccountId: account.id,
      amountCents: 4000, date: at('2026-10-02') };
    const payment = transfers.create(request);
    expect(transfers.create(request)).toEqual(payment);
    expect(transfers.list().total).toBe(1);
    expect((await save()).json().summary).toMatchObject({
      dueCents: 3000, unbilledCents: 2000, balanceCents: -5000, reminder: '2026-09-25',
      statements: [{ billedCents: 10000, paidCents: 4000, refundCents: 3000, remainingCents: 3000 }],
    });
    const report = await app.inject({ method: 'GET', url: '/api/v1/stats/report?kind=year&year=2026', headers: { cookie: session } });
    expect(report.json().summary).toMatchObject({ expenseCents: 12000, incomeCents: 3000, refundIncomeCents: 3000, expenseCount: 3 });
    const balances = new AccountBalanceService(db).balances();
    expect(balances.totalBalanceCents).toBe(-9000);
    expect(balances.items.find(row => row.accountId === account.id)?.balanceCents).toBe(-5000);
    transfers.update(payment.id, { amountCents: 7000 });
    expect((await get()).json().items[0].summary).toMatchObject({ dueCents: 0, reminder: null });
    transfers.softDelete(payment.id);
    expect((await get()).json().items[0].summary).toMatchObject({ dueCents: 7000, reminder: '2026-09-25' });
  });

  it('restates edited, deleted and restored facts and only credits refunds actually received on this card', async () => {
    const item = spend(6000);
    const refund = bills.create({ type: 1, isRefund: true, date: at('2026-10-01'), accountId: cash, amountCents: 2000,
      categoryId: 'builtin-income-refund', refundLinkedTxIds: [item.id] });
    expect((await save()).json().summary.dueCents).toBe(6000);
    bills.update(refund.id, { accountId: account.id });
    expect((await get()).json().items[0].summary.dueCents).toBe(4000);
    bills.softDelete(item.id);
    expect((await get()).json().items[0].summary).toMatchObject({ dueCents: 0, creditCents: 2000 });
    bills.restore(item.id);
    expect((await get()).json().items[0].summary.dueCents).toBe(4000);
    bills.update(item.id, { date: at('2026-09-26') });
    expect((await get()).json().items[0].summary).toMatchObject({ dueCents: 0, unbilledCents: 4000 });
  });

  it('includes both card transfer sides, income, active corrections and known future facts in the book balance', async () => {
    spend(1000);
    const second = master.createAccount({ name: '另一张卡', type: 2, initialBalanceCents: -200, includeInAssets: false });
    transfers.create({ fromAccountId: second.id, toAccountId: account.id, amountCents: 300, date: now });
    db.prepare('INSERT INTO salary_records (id, amount_cents, account_id, date, updated_at) VALUES (?, ?, ?, ?, ?)')
      .run('fixture-credit', 100, account.id, now, now);
    db.prepare(`INSERT INTO account_reconciliation_adjustments
      (id, account_id, book_balance_cents, actual_balance_cents, adjustment_cents, reason, recorded_at, reversed_at, updated_at)
      VALUES ('active', ?, -600, -500, 100, 'fixture', ?, NULL, ?), ('reversed', ?, -600, -550, 50, 'fixture', ?, ?, ?)`)
      .run(account.id, now, now, account.id, now, now, now);
    transfers.create({ fromAccountId: cash, toAccountId: account.id, amountCents: 500, date: now + 1000 });
    expect((await save()).statusCode).toBe(200);
    expect((await save({ expectedUpdatedAt: second.updatedAt }, '/api/v1/accounts/' + second.id + '/credit-card')).statusCode).toBe(200);
    const cards = (await get()).json().items;
    expect(cards).toHaveLength(2);
    expect(cards[0].summary).toMatchObject({ dueCents: 500, futureCount: 1, futureNetCents: 500,
      statements: [{ paidCents: 300, otherCreditCents: 200 }] });
    expect(cards[1].summary).toMatchObject({ unbilledCents: 300, openingDueCents: 200 });
    for (const row of new AccountBalanceService(db).balances().items.filter(row => row.type === 2)) {
      expect(cards.find((c: { accountId: string }) => c.accountId === row.accountId).summary.balanceCents).toBe(row.balanceCents);
    }
    now += 1000;
    expect((await get()).json().items[0].summary).toMatchObject({ dueCents: 0, futureCount: 0 });
  });

  it('protects settings and account versions, recomputes on an explicit change and pauses disabled reminders', async () => {
    spend(500);
    expect((await save()).json().summary.reminder).toBe('2026-09-25');
    expect((await save({ dueDay: 9 })).statusCode).toBe(409);
    expect((await save({ expectedRevision: 1, statementDay: 24, reminderDays: null })).json()).toMatchObject({
      revision: 2, summary: { unbilledCents: 500, dueCents: 0, reminder: null },
    });
    expect((await save({ expectedRevision: 2 })).statusCode).toBe(200);
    const off = master.setAccountDisabled(account.id, true, account.updatedAt);
    expect((await get()).json().items[0]).toMatchObject({ disabled: true, summary: { dueCents: 500, reminder: null } });
    expect((await save({ expectedRevision: 3, expectedUpdatedAt: off.updatedAt })).statusCode).toBe(409);
    master.setAccountDisabled(account.id, false, off.updatedAt);
    expect((await save({ expectedRevision: 3 })).statusCode).toBe(409);
    expect((await get()).json().items[0].summary.reminder).toBe('2026-09-25');
    master.deleteAccount(account.id);
    expect((await get()).json().items).toEqual([]);
    expect((await get('?accountId=' + account.id)).statusCode).toBe(404);
  });

  it('requires authentication and CSRF and excludes non-cards and invalid filters', async () => {
    expect((await app.inject({ method: 'GET', url: list })).statusCode).toBe(401);
    expect((await app.inject({ method: 'PUT', url: path(), payload: payload(), headers: { 'x-requested-with': 'fetch' } })).statusCode).toBe(401);
    expect((await app.inject({ method: 'PUT', url: path(), payload: payload(), headers: { cookie: session } })).statusCode).toBe(403);
    for (const filter of ['?other=1', '?accountId=', '?accountId=a&accountId=b', '?accountId=%20x']) {
      expect((await get(filter)).statusCode).toBe(400);
    }
    expect((await get('?accountId=' + cash)).statusCode).toBe(404);
    expect((await save({}, '/api/v1/accounts/' + cash + '/credit-card')).statusCode).toBe(404);
    master.updateAccount(account.id, { type: 1 });
    expect((await save()).statusCode).toBe(404);
    expect((await get()).json().items).toEqual([]);
  });

  it('rejects invalid settings without persisting a version', async () => {
    for (const fields of [{ statementDay: 0 }, { statementDay: 25.5 }, { dueDay: '1' }, { dueDay: 32 },
      { reminderDays: -1 }, { reminderDays: 15 }, { reminderDays: undefined }, { expectedRevision: -1 },
      { expectedUpdatedAt: null }, { balanceCents: 200 }]) {
      expect((await save(fields)).statusCode).toBe(400);
    }
    expect((await get()).json().items[0].revision).toBe(0);
  });

  it('reconstructs the same card from a SQLite snapshot after repeated initialization', async () => {
    spend(4500);
    transfers.create({ fromAccountId: cash, toAccountId: account.id, date: now, amountCents: 1500 });
    const saved = await save();
    expect(saved.statusCode).toBe(200);
    expect(saved.json().summary.dueCents).toBe(3000);
    const restored = new Database(db.serialize());
    try {
      initializeDatabase(restored, null);
      initializeDatabase(restored, null);
      const service = new CreditCardService(restored, { now: () => now });
      expect(service.list({}).items).toEqual([saved.json()]);
      expect(JSON.parse(restored.prepare('SELECT value_json FROM settings WHERE key = ?').pluck()
        .get('credit-card:' + account.id) as string)).toEqual({ revision: 1, settings: days });
      now = at('2026-10-11');
      expect(service.list({}).items[0]?.summary).toMatchObject({ overdueCents: 3000, reminder: '2026-09-25' });
    } finally { restored.close(); }
  });

  it('rolls back preferences when the derived statement exceeds safe integer cents', async () => {
    spend(Number.MAX_SAFE_INTEGER);
    const second = spend(1);
    expect((await save()).statusCode).toBe(400);
    bills.softDelete(second.id);
    expect((await get()).json().items[0].revision).toBe(0);
  });
});
