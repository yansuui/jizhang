import { randomUUID } from 'node:crypto';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { TransferService } from '../src/services/transfer-service.js';
import { CreditCardService } from '../src/services/credit-card-service.js';
import { AuthService } from '../src/services/auth-service.js';
import { MasterDataService } from '../src/services/master-data-service.js';

const cash = 'builtin-default-account';
const at = (day: string) => Date.parse(day + 'T12:00:00+08:00');
const path = '/api/v1/installments';
let card: ReturnType<MasterDataService['createAccount']>;
let bills: TransactionService;
let transfers: TransferService;
let purchase: ReturnType<TransactionService['create']>;
let now: number;
let db: Db;
let app: FastifyInstance;
let session: string;
let master: MasterDataService;
let expectedUserId: string;
const get = (url = path) => app.inject({ method: 'GET', url, headers: { cookie: session } });
const post = (payload: Record<string, unknown>, id?: string) => app.inject({
  method: 'POST', url: id ? path + '/' + id + '/actions' : path,
  headers: { cookie: session, 'x-requested-with': 'fetch' }, payload,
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
  card = master.createAccount({ type: 2, name: '示例卡', initialBalanceCents: 0 });
  new CreditCardService(db, clock).save(card.id, { statementDay: 25, dueDay: 10, reminderDays: 3,
    expectedRevision: 0, expectedUpdatedAt: card.updatedAt });
  purchase = bills.create({ type: 0, amountCents: 10001, date: at('2026-09-25'),
    categoryId: 'builtin-expense-other', accountId: card.id });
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

const summary = async () => (await get('/api/v1/accounts/credit-cards')).json().items[0].summary;
const options = async (id?: string) => {
  const page = await get(path + '/options' + (id ? '?planId=' + id : ''));
  expect(page.statusCode).toBe(200);
  return page.json().items;
};
const plan = async () => (await get()).json().items[0];
const opening = async () => ({ operationId: randomUUID(), expectedUserId, source: (await options())[0], feeCents: 5, periods: 3 });
const transfer = (amountCents: number) => transfers.create({
  amountCents, fromAccountId: cash, toAccountId: card.id, date: now,
});
async function create() {
  const result = await post(await opening());
  expect(result.statusCode).toBe(201);
  return result.json().planId as string;
}
async function payment(id: string) {
  return { operationId: randomUUID(), expectedUserId, action: 'pay', expectedRevision: 0, expectedRefundCents: 0,
    source: (await options(id))[0], principalCents: 3333, feeCents: 1, feeCategoryId: 'builtin-expense-other' };
}
const cancel = () => ({ operationId: randomUUID(), expectedUserId, action: 'cancel', expectedRevision: 0, expectedRefundCents: 0 });
function refund(amountCents: number, accountId = card.id, ids = [purchase.id]) {
  return bills.create({ type: 1, amountCents, accountId, categoryId: 'builtin-income-refund', date: now,
    isRefund: true, refundLinkedTxIds: ids });
}

describe('installments', () => {
  it('changes billing dates only, never principal, even when replayed or cancelled', async () => {
    expect(await summary()).toMatchObject({ dueCents: 10001, balanceCents: -10001 });
    const start = await opening();
    expect(start.source.id).toBe(purchase.id);
    const result = await post(start);
    expect(result.statusCode).toBe(201);
    const { planId } = result.json();
    expect((await post(start)).json()).toEqual(result.json());
    expect((await post({ ...start, operationId: randomUUID() })).statusCode).toBe(409);
    expect(await summary()).toMatchObject({ dueCents: 3333, unbilledCents: 6668, futureCount: 0, balanceCents: -10001 });
    expect(await plan()).toMatchObject({ id: planId, remainingCents: 10001, dueCents: 10006, status: 'open' });
    expect((await get('/api/v1/accounts/balances')).json().totalBalanceCents).toBe(-10001);
    expect((await get('/api/v1/ledger-entries')).json().total).toBe(1);
    expect(await options()).toEqual([]);
    const stop = cancel();
    expect((await post(stop, planId)).statusCode).toBe(201);
    expect((await post(stop, planId)).statusCode).toBe(201);
    expect(await plan()).toBeUndefined();
    expect(await summary()).toMatchObject({ dueCents: 10001, balanceCents: -10001 });
    expect(await create()).not.toBe(planId);
  });
  it('matches an existing transfer once, books actual fees, and settles early without future charges', async () => {
    const id = await create();
    const receipt = transfer(10003);
    const first = await payment(id);
    const result = await post(first, id);
    expect(result.statusCode).toBe(201);
    expect((await post(first, id)).json()).toEqual(result.json());
    expect((await get('/api/v1/financial-planning/operations/' + first.operationId)).json().response).toEqual(result.json());
    expect((await post({ ...first, feeCents: 5 }, id)).statusCode).toBe(409);
    expect(await plan()).toMatchObject({ paidCents: 3333, paidFeeCents: 1, dueCents: 6672,
      payments: [{ transferId: receipt.id, feeTransactionId: result.json().feeTransactionId }] });
    expect((await options(id))[0].availableCents).toBe(6669);
    const pay = { ...await payment(id), expectedRevision: 1, action: 'settle', principalCents: 6668 };
    expect((await post(pay, id)).statusCode).toBe(201);
    expect(await options(id)).toEqual([]);
    expect(await plan()).toMatchObject({ paidCents: 10001, paidFeeCents: 2, dueCents: 0, status: 'settled' });
    expect(await summary()).toMatchObject({ dueCents: 0, unbilledCents: 0, balanceCents: 0 });
    expect((await get('/api/v1/transfers')).json()).toMatchObject({ total: 1, items: [{ installmentLinked: true }] });
    expect((await get('/api/v1/accounts/balances')).json().totalBalanceCents).toBe(-10003);
    expect((await get('/api/v1/stats/report?kind=year&year=2026')).json().summary)
      .toMatchObject({ expenseCents: 10003, expenseCount: 3, incomeCents: 0 });
    const restored = new Database(db.serialize());
    try {
      initializeDatabase(restored, null);
      initializeDatabase(restored, null);
      expect(restored.prepare('SELECT SUM(principal_cents) FROM installment_payments').pluck().get()).toBe(10001);
      expect(restored.pragma('foreign_key_check')).toEqual([]);
    } finally { restored.close(); }
  });

  it('keeps the original gross expense and actual fee when a full return arrives after a payment', async () => {
    const id = await create();
    transfer(3334);
    expect((await post(await payment(id), id)).statusCode).toBe(201);
    const returned = refund(10001);
    expect(await plan()).toMatchObject({ status: 'returned', returnedCents: 6668, paidFeeCents: 1, dueCents: 0 });
    expect(await summary()).toMatchObject({ creditCents: 3333, balanceCents: 3333 });
    expect((await get('/api/v1/stats/report?kind=year&year=2026')).json().summary)
      .toMatchObject({ expenseCents: 10002, incomeCents: 10001, netConsumptionCents: 1 });
    bills.softDelete(returned.id);
    expect(await plan()).toMatchObject({ status: 'open', returnedCents: 0, remainingCents: 6668 });
  });

  it('does not infer repayments from shared, cross-account or future refunds', async () => {
    const id = await create();
    const second = bills.create({ type: 0, amountCents: 500, date: now, accountId: card.id, categoryId: 'builtin-expense-other' });
    refund(300, card.id, [purchase.id, second.id]);
    refund(200, cash);
    bills.create({ type: 1, amountCents: 100, accountId: card.id, categoryId: 'builtin-income-refund', date: now + 1,
      isRefund: true, refundLinkedTxIds: [purchase.id] });
    expect(await plan()).toMatchObject({ excludedRefund: true, refundCents: 0, remainingCents: 10001 });
    transfer(3334);
    const pay = await payment(id);
    now++;
    expect(await plan()).toMatchObject({ refundCents: 100, remainingCents: 9901 });
    expect((await post(pay, id)).statusCode).toBe(409);
    expect((await post({ ...pay, expectedRefundCents: 100 }, id)).statusCode).toBe(201);
  });

  it('accepts only the assigned share of a fully attributed shared refund', async () => {
    await create();
    const other = bills.create({ type: 0, amountCents: 2000, date: now, accountId: card.id, categoryId: 'builtin-expense-other' });
    const receipt = refund(3000, card.id, [purchase.id, other.id]);
    expect(await plan()).toMatchObject({ excludedRefund: true, refundCents: 0 });
    const url = '/api/v1/financial-planning/refunds/' + receipt.id;
    const { refund: review } = (await get(url)).json();
    const originals = review.originals.map((row: { transactionId: string; transactionToken: string }) =>
      ({ transactionId: row.transactionId, expectedTransactionToken: row.transactionToken }));
    const splits = [{ originalTransactionId: purchase.id, amountCents: 1800 }, { originalTransactionId: other.id, amountCents: 1200 }];
    const result = await app.inject({ method: 'PUT', url: url + '/splits',
      headers: { cookie: session, 'x-requested-with': 'fetch' }, payload: { operationId: randomUUID(),
        expectedRevision: review.revision, expectedRefundToken: review.refundToken, originals, splits } });
    expect(result.statusCode).toBe(200);
    expect(await plan()).toMatchObject({ excludedRefund: false, refundCents: 1800, remainingCents: 8201 });
    expect((await get('/api/v1/stats/report?kind=year&year=2026')).json().summary)
      .toMatchObject({ expenseCents: 12001, incomeCents: 3000 });
  });

  it('prevents two plans consuming the same part of a transfer', async () => {
    const first = await create();
    bills.create({ type: 0, amountCents: 10001, date: now, accountId: card.id, categoryId: 'builtin-expense-other' });
    const second = await create();
    const original = transfer(6668);
    const a = await payment(first);
    const b = await payment(second);
    expect(a.source).toMatchObject({ id: original.id, originId: cash, availableCents: 6668 });
    expect((await post(a, first)).statusCode).toBe(201);
    expect((await post(b, second)).statusCode).toBe(409);
    const fresh = await payment(second);
    expect(fresh.source.availableCents).toBe(3334);
    expect((await post(fresh, second)).statusCode).toBe(201);
    expect(await options(first)).toEqual([]);
    expect(await options(second)).toEqual([]);
    expect((await get('/api/v1/transfers')).json().total).toBe(1);
    expect((await get('/api/v1/accounts/balances')).json().totalBalanceCents).toBe(-20004);
  });

  it('locks linked economic facts, releasing them on cancellation and preserving actual payments', async () => {
    const id = await create();
    const t = transfer(3334);
    const result = await post(await payment(id), id);
    const fee = result.json().feeTransactionId;
    expect(fee).toBeTruthy();
    for (const bill of [purchase.id, fee]) {
      expect((await get('/api/v1/transactions/' + bill + '?offlineEdit=1')).json())
        .toMatchObject({ installmentId: id, offlineEdit: { ordinary: false } });
      expect(() => bills.update(bill, { note: '修改' })).toThrow();
      expect(() => bills.softDelete(bill)).toThrow();
      expect(() => db.prepare('UPDATE transactions SET amount_cents=42 WHERE id=?').run(bill)).toThrow();
    }
    expect(() => transfers.softDelete(t.id)).toThrow();
    expect(() => transfers.update(t.id, { amountCents: 123 })).toThrow();
    expect(() => db.prepare('UPDATE transfers SET deleted=1 WHERE id=?').run(t.id)).toThrow();
    expect(() => master.updateAccount(card.id, { type: 1 })).toThrow();
    expect(() => master.deleteAccount(card.id)).toThrow();
    expect((await post(cancel(), id)).statusCode).toBe(409);
    expect((await post({ ...cancel(), expectedRevision: 1 }, id)).statusCode).toBe(201);
    expect(transfers.getById(t.id)?.amountCents).toBe(3334);
    expect(bills.getById(fee)?.amountCents).toBe(1);
    expect((await get('/api/v1/accounts/balances')).json().totalBalanceCents).toBe(-10002);
    transfers.softDelete(t.id);
    bills.softDelete(fee);
    bills.softDelete(purchase.id);
  });

  it('guards account, card settings, transfer and plan versions even on concurrent submissions', async () => {
    const stale = await opening();
    new CreditCardService(db).save(card.id, { statementDay: 26, dueDay: 10, reminderDays: null,
      expectedUpdatedAt: card.updatedAt, expectedRevision: 1 });
    expect((await post(stale)).statusCode).toBe(409);
    const id = await create();
    const t = transfer(3334);
    const bad = await payment(id);
    transfers.update(t.id, { amountCents: 3335 });
    expect((await post(bad, id)).statusCode).toBe(409);
    const pay = await payment(id);
    const other = { ...pay, operationId: randomUUID() };
    const responses = await Promise.all([post(pay, id), post(other, id)]);
    expect(responses.map(row => row.statusCode).sort()).toEqual([201, 409]);
    const active = responses[0].statusCode === 201 ? pay : other;
    master.setAccountDisabled(card.id, true, card.updatedAt);
    expect((await post(active, id)).statusCode).toBe(201);
    expect((await post({ ...await payment(id), source: bad.source, principalCents: 3334, expectedRevision: 1 }, id)).statusCode).toBe(409);
    expect(await plan()).toMatchObject({ revision: 1, disabled: true });
  });

  it('rolls back a fee and receipt if matching fails, then safely retries', async () => {
    const id = await create();
    transfer(3334);
    const pay = await payment(id);
    db.exec("CREATE TRIGGER break_match BEFORE INSERT ON installment_payments BEGIN SELECT RAISE(ABORT, 'fixture'); END");
    expect((await post(pay, id)).statusCode).toBe(500);
    expect((await get('/api/v1/financial-planning/operations/' + pay.operationId)).statusCode).toBe(404);
    expect((await get('/api/v1/transactions')).json().total).toBe(1);
    db.exec('DROP TRIGGER break_match');
    expect((await post(pay, id)).statusCode).toBe(201);
  });

  it('rejects invalid terms, incorrect amounts and unmatched sources', async () => {
    const input = await opening();
    for (const fields of [{ periods: 1 }, { periods: 61 }, { feeCents: -1 }, { periods: 2.5 },
      { feeCents: Number.MAX_SAFE_INTEGER }, { unexpected: true }]) {
      expect((await post({ ...input, ...fields })).statusCode).toBe(400);
    }
    expect((await post({ ...input, expectedUserId: 'other' })).statusCode).toBe(409);
    const id = await create();
    transfer(3333);
    const pay = await payment(id);
    expect((await post(pay, id)).statusCode).toBe(400);
    expect((await post({ ...pay, action: 'settle' }, id)).statusCode).toBe(409);
    expect((await post({ ...pay, principalCents: 0 }, id)).statusCode).toBe(409);
    expect((await post({ ...pay, source: input.source }, id)).statusCode).toBe(409);
    expect((await get(path + '/options?offset=-1')).statusCode).toBe(400);
    expect((await get(path + '/options?offset=0&offset=10')).statusCode).toBe(400);
  });

  it('requires a session and CSRF check and supports paging older purchases', async () => {
    for (const url of [path, path + '/options']) expect((await app.inject({ url })).statusCode).toBe(401);
    expect((await app.inject({ method: 'POST', url: path, headers: { cookie: session }, payload: {} })).statusCode).toBe(403);
    for (let i = 0; i < 50; i++) bills.create({
      accountId: card.id, amountCents: 100, type: 0, date: now, categoryId: 'builtin-expense-other',
    });
    const page = (await get(path + '/options')).json();
    expect(page.hasMore).toBe(true);
    expect(page.items).toHaveLength(50);
    expect((await get(path + '/options?offset=50')).json()).toMatchObject({ hasMore: false, items: [{ id: purchase.id }] });
  });
});
