import Database from 'better-sqlite3';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { AccountBalanceService } from '../src/services/account-balance-service.js';
import { AuthService } from '../src/services/auth-service.js';
import { MasterDataService } from '../src/services/master-data-service.js';
import { NetAssetHistoryService } from '../src/services/net-asset-history-service.js';
import { TransactionService } from '../src/services/transaction-service.js';

const CASH = 'builtin-default-account';
const instant = (value: string) => new Date(value + '+08:00').getTime();
let db: Db;
let now: number;
let history: NetAssetHistoryService;
let sequence: number;
function account(initialBalanceCents = 0, extra: Record<string, unknown> = {}) {
  return new MasterDataService(db, { now: () => now }).createAccount({ name: 'fixture-account', type: 1, initialBalanceCents, ...extra });
}
function bill(amountCents: number, date: number, accountId = CASH) {
  return new TransactionService(db, { now: () => now }).create({ type: 0, amountCents, date, accountId, categoryId: 'builtin-expense-food' });
}
function transfer(from: string, to: string, amount: number, date: number) {
  db.prepare('INSERT INTO transfers (id, from_account_id, to_account_id, amount_cents, date, updated_at) VALUES (?, ?, ?, ?, ?, ?)').run('fixture-transfer-' + sequence++, from, to, amount, date, now);
}
function adjustment(amount: number, date: number, reversedAt: number | null = null) {
  db.prepare(`INSERT INTO account_reconciliation_adjustments (id, account_id, book_balance_cents, actual_balance_cents, adjustment_cents, reason, recorded_at, reversed_at, updated_at)
    VALUES (?, ?, 0, ?, ?, 'fixture-reason', ?, ?, ?)`).run('fixture-adjustment-' + sequence++, CASH, amount, amount, date, reversedAt, now);
}
const read = (extra: Record<string, unknown> = {}) => history.get({ months: '2', endMonth: '2026-10', ...extra });
beforeEach(() => {
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  now = instant('2026-10-15T12:00:00');
  sequence = 0;
  history = new NetAssetHistoryService(db, { now: () => now });
});
afterEach(() => db.close());

describe('net asset history read model', () => {
  it.each(['12', '24', '60'])('accepts a %s-month history ending at year end', (months) => {
    const result = read({ months, endMonth: '2025-12' });
    expect(result.points).toHaveLength(Number(months));
    expect(result.points.at(-1)?.month).toBe('2025-12');
    expect(result.points[0]?.month).toMatch(/-01$/);
  });
  it('returns Beijing month ends, a partial current month and explicit unknown opening dates without writing', () => {
    db.prepare('UPDATE accounts SET initial_balance_cents = 10_000 WHERE id = ?').run(CASH);
    const before = db.prepare('SELECT total_changes() AS count').get();
    const result = read();
    expect(db.prepare('SELECT total_changes() AS count').get()).toEqual(before);
    expect(result).toMatchObject({ timeZone: 'Asia/Shanghai', complete: false, basis: 'current-ledger-current-scope', openingBalancePolicy: 'unknown-date-carried-back', changeCents: 0 });
    expect(result.opening).toMatchObject({ at: instant('2026-09-01T00:00:00') - 1, netCents: 10_000 });
    expect(result.points.map((point) => [point.month, point.at, point.complete])).toEqual([['2026-09', instant('2026-10-01T00:00:00') - 1, false], ['2026-10', now, false]]);
    expect(result.contributions[0]).toMatchObject({ openingBalanceEffectiveAt: null });
    expect(result.warnings.length).toBeGreaterThan(0);
  });
  it('includes pre-range facts and places boundary bills in their correct Beijing month', () => {
    const edge = instant('2026-10-01T00:00:00');
    bill(500, instant('2026-08-20T12:00:00'));
    bill(1000, edge - 1); bill(2000, edge);
    const result = read();
    expect(result.opening.netCents).toBe(-500);
    expect(result.points.map((point) => point.netCents)).toEqual([-1500, -3500]);
    expect(result.changeCents).toBe(-3000);
  });
  it('counts independent salary and a shared refund only once at their book dates', () => {
    const first = bill(6000, instant('2026-09-05T12:00:00'));
    const second = bill(4000, instant('2026-09-06T12:00:00'));
    db.prepare('INSERT INTO salary_records (id, amount_cents, account_id, date, updated_at) VALUES (?, ?, ?, ?, ?)').run('fixture-salary', 800_000, CASH, instant('2026-09-01T12:00:00'), now);
    new TransactionService(db, { now: () => now }).create({ type: 1, amountCents: 3000, date: instant('2026-10-01T12:00:00'), accountId: CASH, categoryId: 'builtin-income-refund', isRefund: true, refundLinkedTxIds: [first.id, second.id] });
    expect(read().points.map((point) => point.netCents)).toEqual([790_000, 793_000]);
  });
  it('preserves transfer net while showing signed account contributions and liabilities', () => {
    db.prepare('UPDATE accounts SET initial_balance_cents = 10_000 WHERE id = ?').run(CASH);
    const card = account(-3000);
    transfer(CASH, card.id, 2000, instant('2026-10-02T12:00:00'));
    const result = read();
    expect(result.closing).toMatchObject({ assetsCents: 8000, liabilitiesCents: 1000, netCents: 7000 });
    expect(result.changeCents).toBe(0);
    expect(result.contributions.find((row) => row.accountId === CASH)?.changeCents).toBe(-2000);
    expect(result.contributions.find((row) => row.accountId === card.id)?.changeCents).toBe(2000);
  });
  it('includes disabled accounts, excludes current opt-outs and deleted accounts, and permits explicit opt-out selection', () => {
    const disabled = account(500); const excluded = account(200, { includeInAssets: false }); const deleted = account(900);
    db.prepare('UPDATE accounts SET disabled = 1 WHERE id = ?').run(disabled.id);
    db.prepare('UPDATE accounts SET deleted = 1 WHERE id = ?').run(deleted.id);
    transfer(CASH, excluded.id, 100, instant('2026-10-02T12:00:00'));
    expect(read().current.netCents).toBe(400);
    expect(read({ accountId: excluded.id }).current.netCents).toBe(300);
    expect(read().contributions.map((row) => row.accountId)).toEqual(expect.arrayContaining([CASH, disabled.id]));
    expect(() => read({ accountId: deleted.id })).toThrow('Account not found');
  });
  it('restates backdated edits, deletion, restoration and opening balance changes', () => {
    const old = bill(1000, instant('2026-09-02T12:00:00'));
    expect(read().points[0]?.netCents).toBe(-1000);
    db.prepare('UPDATE transactions SET amount_cents = 1500 WHERE id = ?').run(old.id);
    expect(read().points[0]?.netCents).toBe(-1500);
    db.prepare('UPDATE transactions SET deleted = 1 WHERE id = ?').run(old.id);
    expect(read().points[0]?.netCents).toBe(0);
    db.prepare('UPDATE transactions SET deleted = 0 WHERE id = ?').run(old.id);
    db.prepare('UPDATE accounts SET initial_balance_cents = 2000 WHERE id = ?').run(CASH);
    expect(read().points[0]?.netCents).toBe(500);
    expect(read().complete).toBe(false);
  });
  it('keeps reconciliation corrections until their recorded reversal time', () => {
    adjustment(2000, instant('2026-09-20T12:00:00'), instant('2026-10-02T12:00:00'));
    expect(read().points.map((point) => point.netCents)).toEqual([2000, 0]);
    expect(read().current.netCents).toBe(new AccountBalanceService(db).balances().totalBalanceCents);
  });
  it('separates future-dated booked balances from as-of-now while matching the account page', () => {
    bill(1000, instant('2026-10-10T12:00:00'));
    bill(3000, now + 1000);
    adjustment(200, now - 1);
    const result = read();
    const balances = new AccountBalanceService(db).balances();
    expect(result.current).toMatchObject({ assetsCents: balances.totalAssetsCents, liabilitiesCents: balances.totalLiabilitiesCents, netCents: balances.totalBalanceCents });
    expect(result.closing.netCents).toBe(-800);
    expect(result).toMatchObject({ futureEntryCount: 1, futureNetCents: -3000 });
    expect(result.contributions[0]?.currentBalanceCents).toBe(-3800);
  });
  it('shows zero for an empty selected scope without inventing missing balances', () => {
    db.prepare('UPDATE accounts SET include_in_assets = 0').run();
    expect(read()).toMatchObject({ complete: true, warnings: [], contributions: [], changeCents: 0 });
  });
  it('handles leap years and process time zones independently', () => {
    now = instant('2028-03-02T12:00:00');
    bill(123, instant('2028-02-29T23:59:59'));
    const result = read({ endMonth: '2028-03' });
    expect(result.points[0]).toMatchObject({ month: '2028-02', at: instant('2028-03-01T00:00:00') - 1, netCents: -123 });
  });
  it.each([
    { months: '0' }, { months: '61' }, { months: '1.5' }, { months: ['2', '3'] }, { months: '1d' },
    { months: '02' }, { endMonth: '2026-13' }, { endMonth: '2026-11' },
    { months: '2', endMonth: '2000-01' }, { other: '1' }, { accountId: '' }, { accountId: ' missing ' },
  ])('rejects invalid exact filters %j', (query) => { expect(() => read(query)).toThrow(); });
  it('rejects overflowing aggregate values instead of returning rounded cents', () => {
    db.prepare('UPDATE accounts SET initial_balance_cents = ? WHERE id = ?').run(Number.MAX_SAFE_INTEGER, CASH);
    account(1);
    expect(() => read()).toThrow('安全整数');
  });
});

describe('net asset history authenticated route', () => {
  it('uses the authentication context, validates duplicate fields and preserves old balances', async () => {
    const config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', JIZHANG_USERNAME: 'fixture-user', JIZHANG_PASSWORD_HASH: 'example-placeholder', DATA_DIR: './data' });
    const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now: () => now });
    await authService.setPassword('fixture-user', 'fixture-token');
    const app = buildApp({ config, db, authService, secureCookies: false, now: () => now });
    try {
      const url = '/api/v1/accounts/net-asset-history';
      expect((await app.inject({ method: 'GET', url })).statusCode).toBe(401);
      const login = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: { 'x-requested-with': 'fetch' }, payload: { username: 'fixture-user', password: 'fixture-token' } });
      const session = login.cookies[0]!;
      const headers = { cookie: session.name + '=' + session.value };
      expect((await app.inject({ method: 'GET', url, headers })).statusCode).toBe(200);
      expect((await app.inject({ method: 'GET', url: url + '?months=2&months=3', headers })).statusCode).toBe(400);
      expect((await app.inject({ method: 'GET', url: url + '?accountId=missing', headers })).statusCode).toBe(404);
      expect((await app.inject({ method: 'GET', url: '/api/v1/accounts/balances', headers })).statusCode).toBe(200);
    } finally { await app.close(); }
  });
});
