import { randomUUID } from 'node:crypto';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { AccountBalanceService } from '../src/services/account-balance-service.js';
import { AuthService } from '../src/services/auth-service.js';
import { InvestmentService } from '../src/services/investment-service.js';
import { MasterDataService } from '../src/services/master-data-service.js';

const cash = 'builtin-default-account';
const at = (day: string) => Date.parse(day + 'T12:00:00+08:00');
const now = at('2026-11-02');
const path = '/api/v1/investments';
const balances = '/api/v1/accounts/balances';
const history = '/api/v1/accounts/net-asset-history?months=3&endMonth=2026-11';
const receipt = '/api/v1/financial-planning/operations/';
let db: Db;
let app: FastifyInstance;
let session: string;
let master: MasterDataService;
let expectedUserId: string;
const get = (url = path) => app.inject({ method: 'GET', url, headers: { cookie: session } });
const post = (payload: Record<string, unknown>, url = path) =>
  app.inject({
    method: 'POST',
    url,
    headers: { cookie: session, 'x-requested-with': 'fetch' },
    payload,
  });
function event(expectedRevision = 0, accountId = cash) {
  return {
    operationId: randomUUID(),
    expectedUserId,
    accountId,
    expectedRevision,
    expectedAccountUpdatedAt: db
      .prepare('SELECT updated_at FROM accounts WHERE id=?')
      .pluck()
      .get(accountId),
    kind: 'buy',
    name: '示例组合',
    quantityMicros: 10000000,
    amountCents: 10000,
    feeCents: 100,
    priceCents: 0,
    date: at('2026-09-20'),
  };
}
const sale = {
  kind: 'sell',
  date: at('2026-10-02'),
  quantityMicros: 4000000,
  amountCents: 4800,
  feeCents: 50,
};
const dividend = {
  kind: 'dividend',
  date: at('2026-10-03'),
  quantityMicros: 0,
  amountCents: 200,
  feeCents: 0,
};
const quote = { ...dividend, kind: 'quote', date: now, amountCents: 0, priceCents: 1300 };

beforeEach(async () => {
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  const clock = { now: () => now };
  master = new MasterDataService(db, clock);
  master.updateAccount(cash, { initialBalanceCents: 20000 });
  const config = loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    JIZHANG_USERNAME: 'fixture-user',
    JIZHANG_PASSWORD_HASH: 'example-placeholder',
    DATA_DIR: './data',
  });
  const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, ...clock });
  await authService.setPassword('fixture-user', 'fixture-token');
  app = buildApp({ config, db, authService, secureCookies: false, ...clock });
  const login = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    headers: { 'x-requested-with': 'fetch' },
    payload: { username: 'fixture-user', password: 'fixture-token' },
  });
  const cookie = login.cookies[0]!;
  session = cookie.name + '=' + cookie.value;
  expectedUserId = (await get('/api/v1/transfers/capabilities')).json().userId;
});
afterEach(async () => {
  await app.close();
  db.close();
});

describe('personal investment history', () => {
  it('settles fees, sales and dividends in cash, changes only inventory on a quote, and does not create bills', async () => {
    expect((await get()).json()).toMatchObject({
      userId: expectedUserId,
      items: [],
      revision: 0,
      totalGainCents: 0,
    });
    expect((await post(event())).statusCode).toBe(201);
    expect((await get(balances)).json()).toMatchObject({
      totalBalanceCents: 20000,
      investmentValueCents: 10100,
      missingPriceCount: 1,
      items: [{ balanceCents: 9900, investmentCashCents: -10100, incomeCents: 0, expenseCents: 0 }],
    });
    expect((await post({ ...event(1), ...sale })).statusCode).toBe(201);
    expect((await post({ ...event(2), ...dividend })).statusCode).toBe(201);
    expect((await get()).json()).toMatchObject({
      realizedCents: 910,
      unrealizedCents: null,
      marketValueCents: null,
      totalGainCents: null,
    });
    expect((await post({ ...event(3), ...quote })).statusCode).toBe(201);
    expect((await get()).json()).toMatchObject({
      revision: 4,
      realizedCents: 910,
      feeCents: 150,
      dividendCents: 200,
      unrealizedCents: 1740,
      totalGainCents: 2650,
      items: [{ quantityMicros: 6000000, costCents: 6060, priceAt: now, priceCents: 1300 }],
    });
    expect((await get(balances)).json()).toMatchObject({
      totalBalanceCents: 22650,
      totalAssetsCents: 22650,
      investmentValueCents: 7800,
      missingPriceCount: 0,
      items: [{ balanceCents: 14850, investmentCashCents: -5150 }],
    });
    expect((await get(history)).json()).toMatchObject({
      points: [
        { netCents: 20000, missingPriceCount: 1 },
        { netCents: 20910, missingPriceCount: 1 },
        { netCents: 22650, missingPriceCount: 0 },
      ],
      contributions: [{ currentBalanceCents: 14850 }, { currentBalanceCents: 7800 }],
      current: { netCents: 22650 },
    });
    expect((await get(history + '&accountId=' + cash)).json().current.netCents).toBe(14850);
    expect((await get(history + '&accountId=holding:' + cash)).json().current.netCents).toBe(7800);
    expect(
      (await get('/api/v1/accounts/' + cash + '/reconciliation')).json().currentBalanceCents,
    ).toBe(14850);
    expect((await get('/api/v1/stats/report?kind=year&year=2026')).json().summary).toMatchObject({
      incomeCents: 0,
      expenseCents: 0,
    });
    expect((await get('/api/v1/ledger-entries')).json().total).toBe(0);
    expect((await get('/api/v1/transfers')).json().total).toBe(0);
  });

  it('settles a delayed dividend on an already closed holding without reviving the position', async () => {
    expect((await post(event())).statusCode).toBe(201);
    const exit = { ...event(1), ...sale, quantityMicros: 10000000, amountCents: 11000 };
    expect((await post(exit)).statusCode).toBe(201);
    expect((await post({ ...event(2), ...dividend })).statusCode).toBe(201);
    expect((await get()).json()).toMatchObject({
      valueCents: 0,
      missingPriceCount: 0,
      realizedCents: 1050,
      totalGainCents: 1050,
    });
    expect((await get(balances)).json()).toMatchObject({
      totalBalanceCents: 21050,
      items: [{ balanceCents: 21050 }],
    });
    expect((await post({ ...event(3), ...quote })).statusCode).toBe(400);
  });

  it('does not turn manual principal tracking or funding transfers into investment gains', async () => {
    const goals = '/api/v1/financial-goals';
    const opening = {
      operationId: randomUUID(),
      expectedRevision: 0,
      goal: 'investment',
      openingCents: 77777,
      openingAt: at('2026-09-01'),
    };
    expect(
      (
        await app.inject({
          method: 'PUT',
          url: goals + '/opening',
          payload: opening,
          headers: { cookie: session, 'x-requested-with': 'fetch' },
        })
      ).statusCode,
    ).toBe(200);
    const bank = master.createAccount({ name: '结算', type: 1, initialBalanceCents: 0 });
    const transfer = {
      fromAccountId: cash,
      toAccountId: bank.id,
      amountCents: 15000,
      date: at('2026-09-18'),
    };
    expect((await post(transfer, '/api/v1/transfers')).statusCode).toBe(201);
    expect((await post(event(0, bank.id))).statusCode).toBe(201);
    expect(
      (
        await post(
          { ...transfer, fromAccountId: bank.id, toAccountId: cash, amountCents: 4500, date: now },
          '/api/v1/transfers',
        )
      ).statusCode,
    ).toBe(201);
    expect((await get(goals)).json().progress.investment.balanceCents).toBe(77777);
    expect((await get()).json()).toMatchObject({ revision: 1, realizedCents: 0, costCents: 10100 });
    expect((await get(balances)).json()).toMatchObject({
      totalBalanceCents: 20000,
      investmentValueCents: 10100,
    });
    expect((await get(history)).json().changeCents).toBe(0);
    expect((await get('/api/v1/transfers')).json().total).toBe(2);
  });

  it('restates average cost and historical valuation from the effective instant, never earlier', async () => {
    await post(event());
    await post({ ...event(1), ...sale });
    const extra = { ...event(2), quantityMicros: 2000000, amountCents: 1900, feeCents: 0 };
    expect((await post(extra)).statusCode).toBe(201);
    expect((await get()).json()).toMatchObject({ realizedCents: 750, costCents: 8000 });
    expect(
      (await post({ ...event(3), ...quote, date: Date.parse('2026-10-01T00:00:00+08:00') }))
        .statusCode,
    ).toBe(201);
    expect((await get(history)).json().points.map((p: { netCents: number }) => p.netCents)).toEqual(
      [20000, 23150, 23150],
    );
    expect(
      (await post({ ...event(4), ...sale, quantityMicros: 8000000, date: now })).statusCode,
    ).toBe(201);
    const invalid = { ...event(5), ...sale, quantityMicros: 1, date: at('2026-09-21') };
    expect((await post(invalid)).statusCode).toBe(400);
    expect((await get(receipt + invalid.operationId)).statusCode).toBe(404);
    expect((await get()).json()).toMatchObject({
      revision: 5,
      costCents: 0,
      totalGainCents: -2500,
      marketValueCents: 0,
    });
  });

  it('excludes cash and holding together, preserves disabled accounts and guards deletion and card conversion', async () => {
    const bank = master.createAccount({
      name: '结算',
      type: 1,
      initialBalanceCents: 11000,
      includeInAssets: false,
    });
    const request = event(0, bank.id);
    expect((await post(request)).statusCode).toBe(201);
    const excluded = (await get(balances)).json();
    expect(excluded.totalBalanceCents).toBe(20000);
    expect(excluded.investmentValueCents).toBeUndefined();
    expect(excluded.missingPriceCount).toBeUndefined();
    expect((await get(history)).json().current.netCents).toBe(20000);
    expect((await get(history + '&accountId=holding:' + bank.id)).json().current.netCents).toBe(
      10100,
    );
    expect(() => master.deleteAccount(bank.id)).toThrow(/投资/);
    expect(() => master.updateAccount(bank.id, { type: 2 })).toThrow(/投资/);
    const changed = master.updateAccount(bank.id, { includeInAssets: true });
    expect(
      (await post({ ...request, operationId: randomUUID(), expectedRevision: 1 })).statusCode,
    ).toBe(409);
    master.setAccountDisabled(bank.id, true, changed.updatedAt);
    expect((await post(event(1, bank.id))).statusCode).toBe(409);
    expect((await post(request)).statusCode).toBe(201);
    expect((await get(history)).json().current.netCents).toBe(31000);
    expect((await get(balances)).json()).toMatchObject({
      totalBalanceCents: 31000,
      investmentValueCents: 10100,
    });
  });

  it('protects a revision under simultaneous attempts, replays only identical requests and survives reopening', async () => {
    const requests = [event(), event()];
    const results = await Promise.all(requests.map((body) => post(body)));
    expect(results.map((r) => r.statusCode).sort()).toEqual([201, 409]);
    const index = results.findIndex((r) => r.statusCode === 201);
    const original = requests[index]!;
    const saved = results[index]!.json();
    expect(saved).toEqual({ revision: 1, request: original });
    expect((await post(original)).json()).toEqual(saved);
    expect((await post({ ...original, name: '另一标的' })).statusCode).toBe(409);
    expect((await get(receipt + original.operationId)).json().response).toEqual(saved);
    const restored = new Database(db.serialize());
    try {
      initializeDatabase(restored, null);
      initializeDatabase(restored, null);
      const investments = new InvestmentService(restored, expectedUserId, () => now);
      expect(investments.post(original)).toEqual(saved);
      expect(investments.list()).toEqual((await get()).json());
      expect(new AccountBalanceService(restored).balances()).toEqual((await get(balances)).json());
      expect(restored.pragma('foreign_key_check')).toEqual([]);
    } finally {
      restored.close();
    }
  });

  it('rolls back a failed receipt and unsafe aggregates together with the event', async () => {
    const input = event();
    db.exec(
      "CREATE TRIGGER reject_receipt BEFORE INSERT ON financial_operations BEGIN SELECT RAISE(ABORT, 'fixture'); END",
    );
    expect((await post(input)).statusCode).toBe(500);
    expect((await get()).json().revision).toBe(0);
    db.exec('DROP TRIGGER reject_receipt');
    expect((await post(input)).statusCode).toBe(201);
    const unsafe = { ...event(1), ...quote, priceCents: Math.floor(Number.MAX_SAFE_INTEGER / 10) };
    expect((await post(unsafe)).statusCode).toBe(400);
    expect((await get(receipt + unsafe.operationId)).statusCode).toBe(404);
    expect((await get()).json().revision).toBe(1);
    expect((await get(balances)).json().totalBalanceCents).toBe(20000);
  });

  it('enforces session, CSRF, integer limits, IDs, valid field combinations, non-card accounts and effective dates', async () => {
    expect((await app.inject({ method: 'GET', url: path })).statusCode).toBe(401);
    expect(
      (
        await app.inject({
          method: 'POST',
          url: path,
          payload: event(),
          headers: { cookie: session },
        })
      ).statusCode,
    ).toBe(403);
    const card = master.createAccount({ name: '示例卡', type: 2, initialBalanceCents: 0 });
    expect((await post(event(0, card.id))).statusCode).toBe(409);
    for (const invalid of [
      { quantityMicros: 0 },
      { quantityMicros: 0.125 },
      { kind: 'transfer' },
      { priceCents: 1 },
      { date: now + 1 },
      { date: 0 },
      { amountCents: Number.MAX_SAFE_INTEGER + 1 },
      { feeCents: -1 },
      { name: ' ' },
      { name: '标的\n名' },
      { currency: 'USD' },
      { operationId: 'example-placeholder' },
      sale,
      quote,
      dividend,
    ]) {
      expect((await post({ ...event(), ...invalid })).statusCode).toBe(400);
    }
    expect((await get()).json().revision).toBe(0);
  });
});
