import { randomUUID } from 'node:crypto';
import { join, relative } from 'node:path';
import Database from 'better-sqlite3';
import { expect, it } from 'vitest';
import { createSystemBackup, restoreSystemBackup } from '../src/cli-system.js';
import { rehearseCurrencyMigration } from '../src/currency-rehearsal.js';
import { ExchangeRateService } from '../src/services/exchange-rate-service.js';
import { spaceFile } from '../src/spaces/ledger.js';
import { useFamilySpace } from './helpers/family-space.js';

const f = useFamilySpace();

it('rehearses each restored private ledger independently and preserves old API requests and receipts', async () => {
  const space = await f.create();
  const path = '/api/v1/exchange-rates';
  const day = '2026-01-31';
  const saved = [];
  const operationId = randomUUID();
  for (const [user, amountCents, rate] of [
    [f.owner, 101, '7.10'],
    [f.member, 502, '6.95'],
  ] as const) {
    const bill = await f.request(user, 'POST', '/api/v1/transactions', {
      accountId: 'builtin-default-account',
      categoryId: 'builtin-expense-food',
      type: 0,
      amountCents,
      date: f.now,
      note: '示例',
    });
    expect(bill.statusCode).toBe(201);
    const request = {
      operationId,
      expectedUserId: user.userId,
      from: 'USD',
      to: 'CNY',
      day,
      source: 'manual',
      value: rate,
      expectedRevision: 0,
    };
    const response = await f.request(user, 'POST', path, request);
    expect(response.statusCode).toBe(201);
    const binding = f.identity.getLedger(user.userId)!;
    saved.push({
      user,
      amountCents,
      request,
      response: response.json(),
      file: relative(f.config.dataDir, binding.dbFile),
    });
  }
  const target = join(f.root, 'restored');
  restoreSystemBackup(createSystemBackup(f.config.dataDir, f.root), target);
  await expect(rehearseCurrencyMigration(join(target, 'auth.db'), f.now)).rejects.toThrow(
    'personal ledger',
  );
  await expect(
    rehearseCurrencyMigration(join(target, spaceFile(space.spaceId)), f.now),
  ).rejects.toThrow('personal ledger');

  for (const entry of saved) {
    const { user, request, response, file, amountCents } = entry;
    const original = await rehearseCurrencyMigration(join(f.config.dataDir, file), f.now);
    const restored = await rehearseCurrencyMigration(join(target, file), f.now);
    expect(restored).toEqual(original);
    const db = new Database(join(target, file), { fileMustExist: true });
    try {
      expect(db.prepare('SELECT MAX(version) FROM schema_migrations').pluck().get()).toBe(34);
      expect(db.prepare('SELECT amount_cents FROM transactions').pluck().all()).toEqual([
        amountCents,
      ]);
      const rates = new ExchangeRateService(db, user.userId, () => f.now);
      const trial = { expectedUserId: user.userId, from: 'USD', day, amount: '1' };
      expect(rates.preview(trial).selected?.id).toBe(response.rate.id);
      const other = saved.find((row) => row !== entry)!;
      expect(() =>
        rates.preview({ ...trial, ref: { id: other.response.rate.id, revision: 1 } }),
      ).toThrow();
      expect(rates.save(request)).toEqual(response);
      expect(db.prepare('SELECT COUNT(*) FROM financial_operations').pluck().get()).toBe(1);
    } finally {
      db.close();
    }
    const replay = await f.request(user, 'POST', path, request);
    expect(replay.json()).toEqual(response);
    const account = await f.request(user, 'GET', '/api/v1/accounts/balances');
    expect(account.json().totalBalanceCents).toBe(-amountCents);
  }
});

it('keeps safe CNY balances exact over HTTP and reports out-of-range totals instead of rounding', async () => {
  const path = '/api/v1/accounts/balances';
  const max = Number.MAX_SAFE_INTEGER;
  f.db
    .prepare("UPDATE accounts SET initial_balance_cents=? WHERE id='builtin-default-account'")
    .run(max);
  const add = f.db
    .prepare(`INSERT INTO transactions(id,type,amount_cents,category_id,account_id,date,updated_at)
    VALUES (?,?,?,?,'builtin-default-account',?,?)`);
  add.run('credit', 1, 2, 'builtin-income-salary', f.now, f.now);
  expect((await f.request(f.owner, 'GET', path)).statusCode).toBe(400);
  add.run('debit', 0, 3, 'builtin-expense-food', f.now, f.now);
  const safe = await f.request(f.owner, 'GET', path);
  expect(safe.statusCode).toBe(200);
  expect(safe.json()).toMatchObject({
    totalBalanceCents: max - 1,
    items: [{ balanceCents: max - 1 }],
  });
  f.db
    .prepare(
      "INSERT INTO accounts(id,name,type,initial_balance_cents,updated_at) VALUES ('extra','示例',1,2,?)",
    )
    .run(f.now);
  expect((await f.request(f.owner, 'GET', path)).statusCode).toBe(400);
  expect((await f.request(f.member, 'GET', path)).json().totalBalanceCents).toBe(0);
});
