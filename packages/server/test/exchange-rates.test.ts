import { randomUUID } from 'node:crypto';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import { expect, it } from 'vitest';
import { createSystemBackup, restoreSystemBackup } from '../src/cli-system.js';
import { ExchangeRateService } from '../src/services/exchange-rate-service.js';
import { useFamilySpace } from './helpers/family-space.js';

const f = useFamilySpace();
const path = '/api/v1/exchange-rates';
const preview = path + '/preview';
const receipt = '/api/v1/financial-planning/operations/';
const day = '2026-01-31';
function trial(amount = '1', from = 'USD') {
  return { expectedUserId: f.owner.userId, day, from, amount };
}
function save(value = '7.10', expectedRevision = 0) {
  return {
    operationId: randomUUID(),
    expectedUserId: f.owner.userId,
    from: 'USD',
    to: 'CNY',
    day,
    value,
    source: 'manual',
    expectedRevision,
  };
}
const post = (payload: Record<string, unknown>, url = path) =>
  f.request(f.owner, 'POST', url, payload);

it('changes the available day at Beijing midnight without applying yesterday’s rate', async () => {
  f.now = Date.parse(day + 'T23:59:59.999+08:00');
  const next = { ...save('7.30'), day: '2026-02-01' };
  expect((await post(save())).statusCode).toBe(201);
  expect((await post(next)).statusCode).toBe(400);
  f.now++;
  expect((await f.request(f.owner, 'GET', path)).json().today).toBe(next.day);
  const today = { ...trial(), day: next.day };
  expect((await post(today, preview)).json().converted).toBeNull();
  expect((await post(next)).statusCode).toBe(201);
  expect((await post(today, preview)).json().converted.minor).toBe(730);
  expect((await post(trial(), preview)).json().converted.minor).toBe(710);
});

it('accepts only one concurrent correction and preserves revision ordering beyond 9', async () => {
  const saved = await post(save());
  const { id } = saved.json().rate;
  const results = await Promise.all([post(save('7.12', 1)), post(save('7.13', 1))]);
  expect(results.map((result) => result.statusCode).sort()).toEqual([201, 409]);
  for (let revision = 2; revision <= 10; revision++) {
    expect((await post(save(String(revision), revision))).statusCode).toBe(201);
  }
  const past = (await post({ ...trial(), ref: { id, revision: 9 } }, preview)).json();
  expect(past).toMatchObject({
    latest: { revision: 11 },
    selected: { revision: 9 },
    converted: { minor: 800 },
  });
});

it('keeps preview and historical rates inside the signed-in personal ledger', async () => {
  expect((await f.app.inject({ method: 'GET', url: path })).statusCode).toBe(401);
  expect(
    (
      await f.app.inject({
        method: 'POST',
        url: path,
        headers: { cookie: f.owner.cookie },
        payload: save(),
      })
    ).statusCode,
  ).toBe(403);
  expect((await f.request(f.owner, 'GET', path + '?day=' + day)).statusCode).toBe(400);
  const metadata = await f.request(f.owner, 'GET', path);
  expect(metadata.json()).toEqual({
    userId: f.owner.userId,
    today: '2026-12-15',
    baseCurrency: 'CNY',
    currencies: { CNY: 2, USD: 2, JPY: 0, KWD: 3 },
  });
  const request = save();
  const saved = await post(request);
  expect(saved.statusCode).toBe(201);
  const { id } = saved.json().rate;
  expect(
    (await f.request(f.member, 'POST', path, { ...request, operationId: randomUUID() })).statusCode,
  ).toBe(409);
  const other = { ...trial(), expectedUserId: f.member.userId };
  expect((await f.request(f.member, 'POST', preview, other)).json().latest).toBeNull();
  expect(
    (await f.request(f.member, 'POST', path, { ...save('6.95'), expectedUserId: f.member.userId }))
      .statusCode,
  ).toBe(201);
  expect((await f.request(f.member, 'POST', preview, other)).json().converted.minor).toBe(695);
  expect(
    (await f.request(f.member, 'POST', preview, { ...other, ref: { id, revision: 1 } })).statusCode,
  ).toBe(409);
  expect((await f.request(f.member, 'GET', receipt + request.operationId)).statusCode).toBe(404);
  expect((await post(trial(), preview)).json().converted.minor).toBe(710);
});

it('uses the exact day and currency, preserves missing and zero, and never writes a preview', async () => {
  const changes = () => f.db.prepare('SELECT total_changes()').pluck().get();
  await f.request(f.owner, 'GET', path);
  const before = changes();
  for (const [from, amount, value, minor] of [
    ['CNY', '90071992547409.91', undefined, Number.MAX_SAFE_INTEGER],
    ['USD', '0', undefined, 0],
    ['JPY', '1', '0.045', 5],
    ['KWD', '-1.005', '23.1', -2322],
    ['JPY', '1', '0.000000000001', 0],
  ] as const) {
    const response = await post({ ...trial(amount, from), value }, preview);
    expect(response.statusCode).toBe(200);
    expect(response.headers['cache-control']).toBe('no-store');
    expect(response.json()).toMatchObject({
      converted: { currency: 'CNY', minor },
      latest: null,
      selected: null,
      trialValue: value ?? null,
    });
  }
  expect(changes()).toBe(before);
  expect((await post(save())).statusCode).toBe(201);
  for (const input of [
    { ...trial(), day: '2026-02-01' },
    { ...trial(), day: '2026-01-30' },
    trial('1', 'JPY'),
  ]) {
    expect((await post(input, preview)).json()).toMatchObject({
      converted: null,
      latest: null,
      selected: null,
    });
  }
});

it('replays first success, detects stale writers and reads earlier versions after restore', async () => {
  const first = save();
  const original = await post(first);
  expect(original.statusCode).toBe(201);
  const { id } = original.json().rate;
  const ref = { id, revision: 1 };
  const correction = { ...save('7.15', 1), source: 'statement' };
  const changed = await post(correction);
  expect(changed.json()).toMatchObject({
    revision: 2,
    rate: { id, revision: 2, value: '7.15', source: 'statement' },
  });
  expect((await post(first)).json()).toEqual(original.json());
  expect((await f.request(f.owner, 'GET', receipt + first.operationId)).json().response).toEqual(
    original.json(),
  );
  expect((await post({ ...first, value: '7.11' })).statusCode).toBe(409);
  expect((await post(save('7.20', 1))).statusCode).toBe(409);
  const previous = { ...trial(), ref };
  const locked = await post(previous, preview);
  expect(locked.json()).toMatchObject({
    converted: { minor: 710 },
    selected: { revision: 1 },
    latest: { revision: 2 },
  });
  expect((await post(trial(), preview)).json().converted.minor).toBe(715);
  for (const invalid of [
    { ...previous, day: '2026-02-01' },
    { ...previous, ref: { id, revision: 3 } },
    { ...previous, ref: { id: 'other', revision: 1 } },
  ])
    expect((await post(invalid, preview)).statusCode).toBe(409);
  const target = join(f.root, 'restored');
  restoreSystemBackup(createSystemBackup(f.config.dataDir, f.root), target);
  const restored = new Database(join(target, 'jizhang.db'), { fileMustExist: true });
  try {
    const service = new ExchangeRateService(restored, f.owner.userId, () => f.now);
    expect(service.preview(previous)).toEqual(locked.json());
    expect(service.preview(trial()).converted?.minor).toBe(715);
    expect(service.save(correction)).toEqual(changed.json());
  } finally {
    restored.close();
  }
});

it('keeps the original CNY ledger and its reports unchanged after preview, save and correction', async () => {
  const entry = await post(
    {
      accountId: 'builtin-default-account',
      categoryId: 'builtin-expense-food',
      type: 0,
      amountCents: 1234,
      date: f.now,
      note: '测试支出',
    },
    '/api/v1/transactions',
  );
  expect(entry.statusCode).toBe(201);
  const facts = async () => {
    const results = [];
    for (const url of [
      '/api/v1/accounts/balances',
      '/api/v1/ledger-entries',
      '/api/v1/transactions',
    ]) {
      const result = await f.request(f.owner, 'GET', url);
      expect(result.statusCode).toBe(200);
      results.push(result.json());
    }
    return results;
  };
  const before = await facts();
  expect(before[0].totalBalanceCents).toBe(-1234);
  await post(trial(), preview);
  expect((await post(save())).statusCode).toBe(201);
  expect((await post(save('7.12', 1))).statusCode).toBe(201);
  expect(await facts()).toEqual(before);
});

it('rejects excess precision, invalid dates, ambiguous inputs and stale or duplicate values', async () => {
  for (const fields of [
    { from: 'CNY' },
    { from: 'usd' },
    { to: 'JPY' },
    { day: '2026-02-29' },
    { day: '2026-12-16' },
    { source: 'automatic' },
    { value: 7.1 },
    { value: '1e2' },
    { value: '0' },
    { value: '1.0000000000001' },
    { billId: 'one' },
  ]) {
    expect((await post({ ...save(), ...fields })).statusCode).toBe(400);
  }
  for (const fields of [
    { amount: 0.1 },
    { amount: '1.0', from: 'JPY' },
    { amount: '90071992547409.92' },
    { amount: '90071992547409.91', value: '2' },
    { value: '0' },
    { value: '1', ref: { id: 'a', revision: 1 } },
  ]) {
    expect((await post({ ...trial(), ...fields }, preview)).statusCode).toBe(400);
  }
  expect((await post(save())).statusCode).toBe(201);
  expect((await post(save('7.10000', 1))).statusCode).toBe(400);
  expect((await post(trial(), preview)).json().latest.revision).toBe(1);
});

it('rolls back a rate when its receipt cannot be committed', async () => {
  const input = save();
  f.db.exec(
    "CREATE TEMP TRIGGER stop_receipt BEFORE INSERT ON financial_operations BEGIN SELECT RAISE(ABORT,'stop receipt'); END",
  );
  expect((await post(input)).statusCode).toBe(500);
  f.db.exec('DROP TRIGGER stop_receipt');
  expect((await post(trial(), preview)).json().latest).toBeNull();
  expect((await post(input)).statusCode).toBe(201);
});
