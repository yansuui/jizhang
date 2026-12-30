import { randomUUID } from 'node:crypto';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { SESSION_COOKIE } from '../src/plugins/auth.js';
import { AuthService } from '../src/services/auth-service.js';

const now = Date.UTC(2026, 11, 15, 4);
const optionsURL = '/api/v1/offline/bill-options';
const writeURL = '/api/v1/offline/transactions';
const csrf = { 'x-requested-with': 'fetch' };
const accountId = 'builtin-default-account';
const categoryId = 'builtin-expense-food';
let db: Db;
let app: FastifyInstance;
let headers: Record<string, string>;
let userId: string;
let bill: Record<string, unknown>;

beforeEach(async () => {
  db = new Database(':memory:');
  initializeDatabase(db, null);
  const config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', DATA_DIR: './data',
    JIZHANG_USERNAME: 'fixture', JIZHANG_PASSWORD_HASH: 'example-placeholder' });
  const authService = new AuthService(db, { sessionTtlDays: 30, now: () => now });
  const stale = await authService.setPassword('former', 'example-placeholder');
  db.prepare('UPDATE users SET id = ? WHERE id = ?').run('00000000-0000-4000-8000-000000000000', stale);
  userId = await authService.setPassword('fixture', 'example-placeholder');
  app = buildApp({ config, db, authService, secureCookies: false, now: () => now });
  const login = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: csrf,
    payload: { username: 'fixture', password: 'example-placeholder' } });
  expect(login.statusCode).toBe(200);
  const cookie = SESSION_COOKIE + '=' + login.cookies.find(item => item.name === SESSION_COOKIE)!.value;
  headers = { cookie, ...csrf };
  const options = await get(optionsURL);
  const category = options.categories.find((row: { id: string }) => row.id === categoryId);
  bill = { operationId: randomUUID(), expectedUserId: userId, expectedAccountUpdatedAt: options.accounts[0].updatedAt,
    expectedCategoryUpdatedAt: category.updatedAt, type: 0, amountCents: 1234, categoryId, accountId,
    date: now - 123, note: '示例支出', tags: ['早餐'], isRefund: false, refundLinkedTxIds: [], fundPurpose: 'joy' };
});

afterEach(async () => { await app.close(); closeDatabase(db); });

async function get(url: string) {
  const response = await app.inject({ url, headers });
  expect(response.statusCode).toBe(200);
  return response.json();
}
function post(overrides: Record<string, unknown> = {}) {
  return app.inject({ method: 'POST', url: writeURL, headers, payload: { ...bill, ...overrides } });
}
function counts() {
  return ['transactions', 'financial_operations'].map(table =>
    db.prepare('SELECT COUNT(*) FROM ' + table).pluck().get());
}

it('returns only current selectable metadata, without balances, and requires login and CSRF', async () => {
  expect((await app.inject({ url: optionsURL })).statusCode).toBe(401);
  expect((await app.inject({ method: 'POST', url: writeURL, headers: csrf, payload: bill })).statusCode).toBe(401);
  expect((await app.inject({ method: 'POST', url: writeURL,
    headers: { cookie: headers.cookie }, payload: bill })).statusCode).toBe(403);
  const options = await get(optionsURL);
  expect(options).toMatchObject({ operationVersion: 1, userId });
  expect(options.accounts[0].id).toBe(accountId);
  expect(options.accounts[0]).not.toHaveProperty('initialBalanceCents');
  db.prepare('UPDATE accounts SET disabled=1 WHERE id=?').run(accountId);
  db.prepare('UPDATE categories SET deleted=1 WHERE id=?').run(categoryId);
  const updated = await get(optionsURL);
  expect(updated.accounts).toEqual([]);
  expect(updated.categories).not.toContainEqual(expect.objectContaining({ id: categoryId }));
  expect(counts()).toEqual([0, 0]);
});

it('recovers a lost response under the signed-in actor and replays before checking changed references', async () => {
  const [first, concurrent] = await Promise.all([post(), post()]);
  expect(first.statusCode).toBe(201);
  expect(concurrent.json()).toEqual(first.json());
  expect(first.json()).toMatchObject({ amountCents: 1234, date: now - 123, fundPurpose: 'joy', tags: ['早餐'] });
  const receipt = await get('/api/v1/financial-planning/operations/' + String(bill.operationId));
  expect(receipt).toMatchObject({ operationId: bill.operationId, method: 'POST', resource: writeURL,
    statusCode: 201, response: first.json() });
  expect((await get('/api/v1/accounts/balances')).totalBalanceCents).toBe(-1234);
  db.prepare('UPDATE categories SET deleted=1 WHERE id=?').run(categoryId);
  expect((await post()).json()).toEqual(first.json());
  for (const changed of [{ amountCents: 1 }, { expectedAccountUpdatedAt: -1 }]) {
    const response = await post(changed);
    expect(response.statusCode).toBe(409);
    expect(response.json().error.code).toBe('FINANCIAL_OPERATION_MISMATCH');
  }
  expect(counts()).toEqual([1, 1]);
});

it('allows two explicitly confirmed income entries and keeps each amount exact', async () => {
  const category = (await get(optionsURL)).categories.find((row: { id: string }) => row.id === 'builtin-income-other');
  const income = { type: 1, categoryId: category.id, expectedCategoryUpdatedAt: category.updatedAt, fundPurpose: null };
  expect((await post(income)).statusCode).toBe(201);
  expect((await post({ ...income, operationId: randomUUID() })).statusCode).toBe(201);
  expect((await get('/api/v1/accounts/balances')).totalBalanceCents).toBe(2468);
  expect(counts()).toEqual([2, 2]);
});

it.each(['disabled', 'deleted', 'categoryVersion', 'accountVersion'])('rejects a stale selection (%s) atomically', async change => {
  if (change === 'disabled') db.prepare('UPDATE accounts SET disabled=1 WHERE id=?').run(accountId);
  if (change === 'deleted') db.prepare('UPDATE categories SET deleted=1 WHERE id=?').run(categoryId);
  if (change === 'categoryVersion') db.prepare('UPDATE categories SET updated_at=updated_at+1 WHERE id=?').run(categoryId);
  if (change === 'accountVersion') db.prepare('UPDATE accounts SET updated_at=updated_at+1 WHERE id=?').run(accountId);
  const response = await post();
  expect(response.statusCode).toBe(409);
  expect(response.json().error.code).toBe('FINANCIAL_REVISION_CONFLICT');
  expect(counts()).toEqual([0, 0]);
});

it('refuses non-ordinary entries, unsafe numbers and incomplete or ambiguous requests', async () => {
  for (const invalid of [{ isRefund: true }, { refundLinkedTxIds: ['receipt'] }, { type: 1 },
    { type: 1, categoryId: 'builtin-income-salary' }, { categoryId: 'builtin-income-refund' },
    { operationId: 'example-placeholder' }, { amountCents: 0.2 }, { amountCents: Number.MAX_SAFE_INTEGER + 1 },
    { date: now - 0.5 }, { tags: ['x'.repeat(33)] }, { expectedCategoryUpdatedAt: null }, { unexpected: 1 }]) {
    expect((await post(invalid)).statusCode).toBe(400);
  }
  expect(counts()).toEqual([0, 0]);
  expect((await post()).statusCode).toBe(201);
});

it('rolls back the transaction if the durable receipt cannot be written', async () => {
  db.exec("CREATE TRIGGER reject_receipt BEFORE INSERT ON financial_operations BEGIN SELECT RAISE(ABORT, 'fixture'); END");
  expect((await post()).statusCode).toBe(500);
  expect(counts()).toEqual([0, 0]);
  db.exec('DROP TRIGGER reject_receipt');
  expect((await post()).statusCode).toBe(201);
  expect(counts()).toEqual([1, 1]);
});

it('detects a category renamed twice in the same clock tick before syncing', async () => {
  const url = '/api/v1/categories/' + categoryId;
  const rename = (name: string) => app.inject({ method: 'PATCH', url, headers, payload: { name } });
  const first = await rename('早午餐');
  expect(first.statusCode).toBe(200);
  const version = first.json().updatedAt;
  const second = await rename('晚餐');
  expect(second.statusCode).toBe(200);
  expect(second.json().updatedAt).toBeGreaterThan(version);
  expect((await post({ expectedCategoryUpdatedAt: version })).statusCode).toBe(409);
  expect(counts()).toEqual([0, 0]);
  expect((await post({ expectedCategoryUpdatedAt: second.json().updatedAt })).statusCode).toBe(201);
});

async function editFixture() {
  const created = (await post()).json();
  const url = writeURL + '/' + created.id;
  const detail = '/api/v1/transactions/' + created.id;
  const source = await get(detail + '?offlineEdit=1');
  expect(source.offlineEdit).toMatchObject({ userId, transactionId: created.id, ordinary: true,
    fundPurposeRevision: created.fundPurposeRevision });
  const payload = { ...bill, operationId: randomUUID(), amountCents: 2345, note: '修改后', fundPurpose: 'reserve',
    expectedUpdatedAt: source.updatedAt, expectedEditRevision: source.offlineEdit.revision,
    expectedTransactionToken: source.offlineEdit.transactionToken, expectedFundPurposeRevision: source.fundPurposeRevision };
  const patch = (overrides: Record<string, unknown> = {}) => app.inject({
    method: 'PATCH', url, headers, payload: { ...payload, ...overrides },
  });
  return { url, detail, source, payload, patch };
}

it('offline edit requires authentication, CSRF, the correct actor and every version guard', async () => {
  expect((await get(optionsURL)).editOperationVersion).toBe(1);
  const { url, detail, source, payload, patch } = await editFixture();
  expect(await get(detail)).not.toHaveProperty('offlineEdit');
  expect((await app.inject({ url: detail + '?offlineEdit=1' })).statusCode).toBe(401);
  expect((await app.inject({ method: 'PATCH', url, headers: csrf, payload })).statusCode).toBe(401);
  expect((await app.inject({ method: 'PATCH', url, headers: { cookie: headers.cookie }, payload })).statusCode).toBe(403);
  for (const invalid of [{ expectedUserId: 'other' }, { expectedCategoryUpdatedAt: -1 }, { expectedAccountUpdatedAt: -1 },
    { expectedFundPurposeRevision: 0 }, { expectedUpdatedAt: now - 1 }, { expectedEditRevision: '0'.repeat(64) },
    { expectedTransactionToken: '0'.repeat(64) }]) {
    expect((await patch(invalid)).statusCode).toBe(409);
  }
  for (const invalid of [{ expectedUpdatedAt: undefined }, { expectedEditRevision: undefined }, { expectedTransactionToken: null },
    { expectedFundPurposeRevision: undefined }, { amountCents: undefined }, { amountCents: 2.5 }, { fundPurpose: undefined },
    { type: undefined }, { isRefund: true }, { categoryId: 'builtin-income-salary' }, { tags: [null] }, { extra: true }]) {
    expect((await patch(invalid)).statusCode).toBe(400);
  }
  expect((await get(detail)).note).toBe(source.note);
  expect(counts()).toEqual([1, 1]);
});

it('offline edit writes once, replays before checking deleted sources and never creates another bill', async () => {
  const { url, detail, source, patch, payload } = await editFixture();
  const [first, second] = await Promise.all([patch(), patch()]);
  expect(first.statusCode).toBe(200);
  expect(second.json()).toEqual(first.json());
  expect(first.json()).toMatchObject({ id: source.id, amountCents: 2345, note: '修改后', fundPurpose: 'reserve' });
  expect(first.json().updatedAt).toBeGreaterThan(source.updatedAt);
  expect((await get('/api/v1/accounts/balances')).totalBalanceCents).toBe(-2345);
  expect(await get('/api/v1/financial-planning/operations/' + payload.operationId)).toMatchObject({
    operationId: payload.operationId, method: 'PATCH', resource: url, statusCode: 200, response: first.json(),
  });
  expect((await patch({ operationId: randomUUID() })).statusCode).toBe(409);
  expect((await patch({ note: '另一份修改' })).json().error.code).toBe('FINANCIAL_OPERATION_MISMATCH');
  expect((await app.inject({ method: 'DELETE', url: detail, headers })).statusCode).toBe(204);
  expect((await patch()).json()).toEqual(first.json());
  expect((await get('/api/v1/accounts/balances')).totalBalanceCents).toBe(0);
  expect(counts()).toEqual([1, 2]);
});

it.each(['note', 'tags', 'same-time-tags', 'purpose', 'deleted', 'restored', 'restored-all', 'disabled', 'refund'])(
  'offline edit rejects a changed source (%s) with a frozen clock', async change => {
    const { source, detail, patch } = await editFixture();
    if (change === 'note' || change === 'tags') {
      const payload = change === 'note' ? { note: '他端更新' } : { tags: ['他端标签'] };
      const changed = await app.inject({ method: 'PATCH', url: detail, headers, payload });
      expect(changed.json().updatedAt).toBeGreaterThan(source.updatedAt);
    } else if (change === 'same-time-tags') {
      db.prepare('UPDATE transactions SET tags_json=? WHERE id=?').run('["新标签"]', source.id);
    } else if (change === 'purpose') {
      db.prepare("UPDATE financial_fund_purposes SET purpose='growth', revision=revision+1 WHERE transaction_id=?").run(source.id);
    } else if (change === 'disabled') {
      db.prepare('UPDATE accounts SET disabled=1 WHERE id=?').run(accountId);
    } else if (change === 'refund') {
      const result = await app.inject({ method: 'POST', url: '/api/v1/transactions', headers, payload: {
        type: 1, categoryId: 'builtin-income-refund', accountId, amountCents: 30, date: now, isRefund: true,
        refundLinkedTxIds: [source.id],
      } });
      expect(result.statusCode).toBe(201);
    } else {
      expect((await app.inject({ method: 'DELETE', url: detail, headers })).statusCode).toBe(204);
      if (change !== 'deleted') {
        const url = '/api/v1/trash/' + (change === 'restored' ? source.id + '/restore' : 'restore-all');
        expect((await app.inject({ method: 'POST', url, headers })).statusCode).toBe(200);
        expect((await get(detail)).updatedAt).toBeGreaterThan(source.updatedAt);
      }
    }
    const before = await app.inject({ url: detail, headers });
    const result = await patch();
    expect(result.statusCode).toBe(409);
    expect(result.json().error.code).toBe(change === 'disabled' ? 'FINANCIAL_REVISION_CONFLICT' : 'FINANCIAL_SOURCE_CHANGED');
    expect((await app.inject({ url: detail, headers })).json()).toEqual(before.json());
    expect(counts()[1]).toBe(1);
  },
);

it('offline edit rolls back the bill and purpose together on receipt failure', async () => {
  const { detail, patch } = await editFixture();
  const before = await get(detail);
  db.exec("CREATE TRIGGER reject_edit BEFORE INSERT ON financial_operations BEGIN SELECT RAISE(ABORT, 'fixture'); END");
  expect((await patch()).statusCode).toBe(500);
  expect(await get(detail)).toEqual(before);
  expect(counts()).toEqual([1, 1]);
  db.exec('DROP TRIGGER reject_edit');
  expect((await patch()).statusCode).toBe(200);
});

it.each(['salary', 'refund'])('offline edit cannot convert an existing %s into an ordinary transaction', async kind => {
  const special = { type: 1, categoryId: 'builtin-income-' + kind, accountId, amountCents: 1200,
    date: now, isRefund: kind === 'refund' };
  const created = await app.inject({ method: 'POST', url: '/api/v1/transactions', headers, payload: special });
  expect(created.statusCode).toBe(201);
  const id = created.json().id;
  const source = await get('/api/v1/transactions/' + id + '?offlineEdit=1');
  expect(source.offlineEdit.ordinary).toBe(false);
  const payload = { ...bill, expectedUpdatedAt: source.updatedAt, expectedEditRevision: source.offlineEdit.revision,
    expectedFundPurposeRevision: source.fundPurposeRevision, expectedTransactionToken: source.offlineEdit.transactionToken };
  const result = await app.inject({ method: 'PATCH', url: writeURL + '/' + id, headers, payload });
  expect(result.statusCode).toBe(409);
  expect(result.json().error.code).toBe('FINANCIAL_SOURCE_CHANGED');
  expect(await get('/api/v1/transactions/' + id)).toMatchObject(special);
  expect(counts()).toEqual([1, 0]);
});

it('offline edit never falls through to a create or a different target, even after purge', async () => {
  const { source, detail, patch, payload } = await editFixture();
  expect((await post(payload)).statusCode).toBe(400);
  const another = await post({ operationId: randomUUID() });
  expect(another.statusCode).toBe(201);
  const other = await app.inject({ method: 'PATCH', url: writeURL + '/' + another.json().id, headers, payload });
  expect(other.statusCode).toBe(409);
  expect((await app.inject({ method: 'DELETE', url: detail, headers })).statusCode).toBe(204);
  expect((await app.inject({ method: 'DELETE', url: '/api/v1/trash/' + source.id, headers })).statusCode).toBe(204);
  expect((await patch()).statusCode).toBe(409);
  expect(counts()).toEqual([1, 2]);
});
