import { randomUUID } from 'node:crypto';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { AuthService } from '../src/services/auth-service.js';
import { MasterDataService } from '../src/services/master-data-service.js';

const cash = 'builtin-default-account';
const at = (day: string) => Date.parse(day + 'T12:00:00+08:00');
const path = '/api/v1/loans';
let now: number;
let db: Db;
let app: FastifyInstance;
let session: string;
let master: MasterDataService;
let expectedUserId: string;
const get = (url = path) => app.inject({ method: 'GET', url, headers: { cookie: session } });
const post = (payload: Record<string, unknown>, id?: string) => app.inject({
  method: 'POST', url: id ? path + '/' + id + '/repayments' : path,
  headers: { cookie: session, 'x-requested-with': 'fetch' }, payload,
});
function entry(principalCents = 100000, accountId = cash) {
  return { operationId: randomUUID(), expectedUserId, accountId,
    expectedAccountUpdatedAt: db.prepare('SELECT updated_at FROM accounts WHERE id=?').pluck().get(accountId),
    principalCents, date: at('2026-10-02') };
}
const loan = () => ({ ...entry(), direction: 'borrow', counterparty: '示例甲', date: at('2026-09-25'), dueDay: '2026-10-08' });
const payment = () => ({ ...entry(30000), expectedRevision: 0, interestCents: 2000, interestCategoryId: 'builtin-expense-other' });

beforeEach(async () => {
  now = at('2026-10-08');
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  const clock = { now: () => now };
  master = new MasterDataService(db, clock);
  const config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', JIZHANG_USERNAME: 'fixture-user',
    JIZHANG_PASSWORD_HASH: 'example-placeholder', DATA_DIR: './data' });
  const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, ...clock });
  await authService.setPassword('fixture-user', 'fixture-token');
  app = buildApp({ config, db, authService, secureCookies: false, ...clock });
  const login = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: { 'x-requested-with': 'fetch' },
    payload: { username: 'fixture-user', password: 'fixture-token' } });
  const cookie = login.cookies[0]!;
  session = cookie.name + '=' + cookie.value;
  expectedUserId = (await get('/api/v1/transfers/capabilities')).json().userId;
});
afterEach(async () => { await app.close(); db.close(); });

describe('loans', () => {
  it('keeps borrowed principal out of income, records interest once and settles in two steps', async () => {
    const request = loan();
    const created = await post(request);
    expect(created.statusCode).toBe(201);
    const { loanId } = created.json();
    expect((await post(request)).json()).toEqual(created.json());
    expect((await get('/api/v1/accounts/balances')).json()).toMatchObject({
      totalBalanceCents: 0, totalAssetsCents: 100000, totalLiabilitiesCents: 100000, payableCents: 100000,
      items: [{ balanceCents: 100000, incomeCents: 0, loanPrincipalCents: 100000, transferInCents: 0 }],
    });
    const first = payment();
    const reply = await post(first, loanId);
    expect(reply.statusCode).toBe(201);
    expect((await post(first, loanId)).json()).toEqual(reply.json());
    expect((await get()).json()).toMatchObject({
      payableCents: 70000, receivableCents: 0, items: [{ id: loanId, revision: 1, remainingCents: 70000,
        interestCents: 2000, status: 'open', repayments: [{ interestTransactionId: reply.json().interestTransactionId }] }],
    });
    expect((await get('/api/v1/accounts/balances')).json()).toMatchObject({ totalBalanceCents: -2000,
      items: [{ balanceCents: 68000, expenseCents: 2000, loanPrincipalCents: 70000 }] });
    expect((await get('/api/v1/stats/report?kind=year&year=2026')).json().summary).toMatchObject({
      incomeCents: 0, expenseCents: 2000, expenseCount: 1,
    });
    expect((await get('/api/v1/ledger-entries')).json().total).toBe(1);
    expect((await get('/api/v1/financial-planning/operations/' + first.operationId)).json().response).toEqual(reply.json());
    expect((await post({ ...entry(70000), expectedRevision: 1, interestCents: 0 }, loanId)).statusCode).toBe(201);
    expect((await get()).json().items[0]).toMatchObject({ remainingCents: 0, status: 'settled', revision: 2, interestCents: 2000 });
    expect((await get('/api/v1/accounts/balances')).json()).toMatchObject({ totalBalanceCents: -2000, payableCents: 0 });
    expect((await post({ ...payment(), expectedRevision: 2 }, loanId)).statusCode).toBe(409);
  });

  it('tracks a loan receivable across accounts and months, separately from interest income', async () => {
    const card = master.createAccount({ name: '示例卡', initialBalanceCents: 0, type: 2 });
    const opened = await post({ ...loan(), direction: 'lend', principalCents: 50000 });
    const { loanId } = opened.json();
    const pay = { ...entry(12000, card.id), expectedRevision: 0, interestCents: 29, interestCategoryId: 'builtin-income-other' };
    expect((await post(pay, loanId)).statusCode).toBe(201);
    const account = '/api/v1/accounts/';
    const history = account + 'net-asset-history?months=2&endMonth=2026-10';
    expect((await get(history)).json()).toMatchObject({
      points: [{ netCents: 0, assetsCents: 50000, liabilitiesCents: 50000 }, { netCents: 29 }],
      current: { assetsCents: 50029, netCents: 29 },
    });
    expect((await get(history + '&accountId=' + card.id)).json().current.netCents).toBe(12029);
    expect((await get(account + 'balances')).json()).toMatchObject({ receivableCents: 38000, totalBalanceCents: 29 });
    const configured = await app.inject({ method: 'PUT', url: account + card.id + '/credit-card',
      headers: { cookie: session, 'x-requested-with': 'fetch' }, payload: { expectedUpdatedAt: card.updatedAt,
        statementDay: 25, dueDay: 10, reminderDays: 3, expectedRevision: 0 } });
    expect(configured.json().summary.balanceCents).toBe(12029);
    expect((await get('/api/v1/stats/report?kind=year&year=2026')).json().summary)
      .toMatchObject({ ordinaryIncomeCents: 29, incomeCents: 29, expenseCents: 0 });
    expect((await get('/api/v1/ledger-entries?kind=salary')).json().total).toBe(0);
    expect((await get('/api/v1/transfers')).json().total).toBe(0);
    now += 86400000;
    expect((await get()).json().items[0]).toMatchObject({ status: 'overdue', remainingCents: 38000 });
  });

  it('accepts interest-only payments, locks the linked bill, and survives a snapshot restore', async () => {
    const { loanId } = (await post(loan())).json();
    const { interestTransactionId } = (await post({ ...payment(), principalCents: 0 }, loanId)).json();
    const url = '/api/v1/transactions/' + interestTransactionId;
    expect((await get(url + '?offlineEdit=1')).json()).toMatchObject({ loanId, offlineEdit: { ordinary: false } });
    expect((await get('/api/v1/transactions')).json().items[0].loanId).toBe(loanId);
    const headers = { cookie: session, 'x-requested-with': 'fetch' };
    expect((await app.inject({ method: 'PATCH', url, headers, payload: { amountCents: 42 } })).statusCode).toBe(409);
    expect((await app.inject({ method: 'DELETE', url, headers })).statusCode).toBe(409);
    expect(() => db.prepare('UPDATE transactions SET deleted=1 WHERE id=?').run(interestTransactionId)).toThrow();
    expect((await get()).json().items[0]).toMatchObject({ remainingCents: 100000, interestCents: 2000 });
    const restored = new Database(db.serialize());
    try {
      initializeDatabase(restored, null);
      initializeDatabase(restored, null);
      expect(restored.prepare('SELECT t.amount_cents FROM loan_repayments r JOIN transactions t ON t.id=r.interest_transaction_id').pluck().get()).toBe(2000);
      expect(restored.pragma('foreign_key_check')).toEqual([]);
    } finally { restored.close(); }
  });

  it('rejects stale or duplicate payments, but returns the original receipt even after disabling an account', async () => {
    const bank = master.createAccount({ type: 1, name: '示例乙', initialBalanceCents: 50000 });
    const { loanId } = (await post(loan())).json();
    const first = { ...payment(), ...entry(50000, bank.id) };
    const second = { ...first, operationId: randomUUID() };
    const results = await Promise.all([post(first, loanId), post(second, loanId)]);
    expect(results.map(row => row.statusCode).sort()).toEqual([201, 409]);
    const success = results[0].statusCode === 201 ? first : second;
    expect((await post({ ...success, principalCents: 40000 }, loanId)).statusCode).toBe(409);
    expect((await post({ ...payment(), principalCents: 50001, expectedRevision: 1 }, loanId)).statusCode).toBe(400);
    master.setAccountDisabled(bank.id, true, bank.updatedAt);
    expect((await post(success, loanId)).statusCode).toBe(201);
    expect((await post({ ...success, operationId: randomUUID(), expectedRevision: 1 }, loanId)).statusCode).toBe(409);
    expect((await get()).json().items[0]).toMatchObject({ remainingCents: 50000, interestCents: 2000 });
    expect(db.prepare('SELECT count(*) FROM transactions').pluck().get()).toBe(1);
  });

  it('rolls back interest, principal and receipt when a later write fails', async () => {
    const { loanId } = (await post(loan())).json();
    const pay = payment();
    db.exec("CREATE TRIGGER break_payment BEFORE INSERT ON loan_repayments BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    expect((await post(pay, loanId)).statusCode).toBe(500);
    expect((await get()).json().items[0].revision).toBe(0);
    expect((await get('/api/v1/financial-planning/operations/' + pay.operationId)).statusCode).toBe(404);
    expect(db.prepare('SELECT count(*) FROM transactions').pluck().get()).toBe(0);
    db.exec('DROP TRIGGER break_payment');
    expect((await post(pay, loanId)).statusCode).toBe(201);
  });

  it('checks authentication, CSRF, dates, fields, integer cents, account versions and category direction', async () => {
    expect((await app.inject({ method: 'GET', url: path })).statusCode).toBe(401);
    expect((await app.inject({ method: 'POST', url: path, payload: loan(), headers: { cookie: session } })).statusCode).toBe(403);
    for (const invalid of [{ principalCents: 0 }, { principalCents: 1.2 }, { principalCents: Number.MAX_SAFE_INTEGER + 1 },
      { operationId: 'example-placeholder' }, { counterparty: ' ' }, { direction: 'other' }, { date: now + 1 },
      { dueDay: '2026-02-30' }, { dueDay: '2026-09-24' }, { interestCents: 3 }]) {
      expect((await post({ ...loan(), ...invalid })).statusCode).toBe(400);
    }
    expect((await post({ ...loan(), expectedAccountUpdatedAt: -1 })).statusCode).toBe(409);
    const { loanId } = (await post({ ...loan(), direction: 'lend' })).json();
    for (const interestCategoryId of ['builtin-expense-other', 'builtin-income-refund', 'builtin-income-salary', 'missing']) {
      expect((await post({ ...payment(), interestCategoryId }, loanId)).statusCode).toBe(400);
    }
    expect((await get()).json().items[0].revision).toBe(0);
  });

  it('keeps obligations separate when the funding account is excluded or disabled', async () => {
    const outside = master.createAccount({ name: '示例乙', type: 1, initialBalanceCents: 0, includeInAssets: false });
    const opened = await post({ ...loan(), ...entry(9000, outside.id) });
    expect(opened.statusCode).toBe(201);
    master.setAccountDisabled(outside.id, true, outside.updatedAt);
    expect((await get('/api/v1/accounts/balances')).json()).toMatchObject({ totalBalanceCents: -9000, payableCents: 9000 });
    expect((await get('/api/v1/accounts/net-asset-history?months=1')).json().current.netCents).toBe(-9000);
    expect((await get('/api/v1/accounts/net-asset-history?months=1&accountId=' + outside.id)).json().current.netCents).toBe(9000);
    expect((await get()).json().accounts).toHaveLength(1);
    const result = await post({ ...entry(9000), interestCents: 0, expectedRevision: 0 }, opened.json().loanId);
    expect(result.statusCode).toBe(201);
    expect((await get()).json().items[0]).toMatchObject({ status: 'settled', remainingCents: 0 });
  });

  it('refuses unsafe aggregate principal and keeps opposite positions separate', async () => {
    expect((await post({ ...loan(), principalCents: Number.MAX_SAFE_INTEGER })).statusCode).toBe(201);
    expect((await post({ ...loan(), principalCents: 1 })).statusCode).toBe(400);
    expect((await post({ ...loan(), direction: 'lend', principalCents: 1000 })).statusCode).toBe(201);
    expect((await get()).json()).toMatchObject({ receivableCents: 1000, payableCents: Number.MAX_SAFE_INTEGER });
  });
});
