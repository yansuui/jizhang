import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { randomUUID } from 'node:crypto';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { parseCsvWithHeader } from '@jizhang/shared';
import { buildApp } from '../src/app.js';
import { loadConfig, type AppConfig } from '../src/config.js';
import { closeDatabase, initializeDatabase, openDatabase, type Db } from '../src/db/index.js';
import { openIdentityStore, type IdentityStore } from '../src/identity/store.js';
import { SESSION_COOKIE, type AuthedRequest } from '../src/plugins/auth.js';
import { AI_PROVIDER_SETTING_KEY } from '../src/services/ai-types.js';
import { AuthService } from '../src/services/auth-service.js';
import { TenantContext, TenantContextManager } from '../src/tenancy/context.js';

const PASSWORD = 'correct horse battery staple';
const NOW = new Date(2026, 9, 20, 12).getTime();
const CSRF = { 'x-requested-with': 'fetch' };
const WEBP = Buffer.from('UklGRigAAABXRUJQVlA4TBsAAAAvF8AFEAYyaRsv9a+zZ9k52l2R/k/Ao6I3URIA', 'base64');
const JOB = 'a'.repeat(32);
let dataDir: string;
let config: AppConfig;
let db: Db;
let identity: IdentityStore;
let app: FastifyInstance;
let owner: string;
let member: string;
let ownerId: string;
let memberId: string;
let fetchImpl: ReturnType<typeof vi.fn<typeof fetch>>;

function request(cookie: string, method: 'GET' | 'POST' | 'PUT' | 'PATCH' | 'DELETE', url: string, payload?: Record<string, unknown>) {
  return app.inject({ method, url, headers: { ...CSRF, cookie }, ...(payload === undefined ? {} : { payload }) });
}

async function login(username: string): Promise<string> {
  const response = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: CSRF, payload: { username, password: PASSWORD } });
  expect(response.statusCode, response.body).toBe(200);
  const token = response.cookies.find((cookie) => cookie.name === SESSION_COOKIE)?.value;
  expect(token).toBeTruthy();
  return `${SESSION_COOKIE}=${token}`;
}

async function startApp() {
  app = buildApp({ config, db, identityStore: identity, fetchImpl, now: () => NOW, secureCookies: false });
  await app.ready();
}

async function reopenDatabasesAndApp() {
  await app.close();
  identity.close();
  closeDatabase(db);
  db = openDatabase(config);
  initializeDatabase(db, null);
  identity = openIdentityStore({ config, legacyDb: db });
  await startApp();
}

async function memberExpense() {
  const result = await request(member, 'GET', '/api/v1/offline/bill-options');
  expect(result.statusCode).toBe(200);
  const options = result.json();
  const account = options.accounts[0];
  const category = options.categories.find((item: { id: string }) => item.id === 'builtin-expense-food');
  return {
    operationId: randomUUID(), expectedUserId: memberId, accountId: account.id, categoryId: category.id,
    expectedAccountUpdatedAt: account.updatedAt, expectedCategoryUpdatedAt: category.updatedAt,
    type: 0, amountCents: 1234, date: NOW, note: '', tags: [], fundPurpose: null, isRefund: false, refundLinkedTxIds: [],
  };
}

beforeEach(async () => {
  dataDir = mkdtempSync(join(tmpdir(), 'jizhang-tenant-test-'));
  config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', JIZHANG_USERNAME: 'owner', JIZHANG_PASSWORD_HASH: 'unused', DATA_DIR: dataDir,
    JIZHANG_AI_ENCRYPTION_KEY: 'ab'.repeat(32), JIZHANG_ITEM_CUTOUT_SERVICE_URL: 'http://jizhang-cutout:8090' });
  db = openDatabase(config);
  initializeDatabase(db, null);
  ownerId = await new AuthService(db, { sessionTtlDays: 30 }).setPassword('owner', PASSWORD);
  identity = openIdentityStore({ config, legacyDb: db });
  const invitation = identity.createInvitation(ownerId);
  memberId = (await identity.register('member', PASSWORD, invitation.code)).id;
  fetchImpl = vi.fn<typeof fetch>(async (_input, init) => {
    if (init?.method === 'POST') return Response.json({ jobId: JOB });
    if (init?.method === 'DELETE') return new Response(null, { status: 204 });
    return Response.json({ jobId: JOB, state: 'ready', message: 'ready', candidates: [] });
  });
  await startApp();
  owner = await login('owner');
  member = await login('member');
});

afterEach(async () => {
  await app?.close();
  identity?.close();
  if (db !== undefined) closeDatabase(db);
  if (dataDir !== undefined) rmSync(dataDir, { recursive: true, force: true });
});

describe('private account route ownership', () => {
  it('keeps offline selections, writes and lost-response recovery with their original account', async () => {
    const optionsURL = '/api/v1/offline/bill-options';
    const writeURL = '/api/v1/offline/transactions';
    const options = (await request(owner, 'GET', optionsURL)).json();
    expect(options.userId).toBe(ownerId);
    expect((await request(member, 'GET', optionsURL)).json().userId).toBe(memberId);
    const category = options.categories.find((row: { id: string }) => row.id === 'builtin-income-other');
    const operationId = randomUUID();
    const payload = { operationId, expectedUserId: ownerId, expectedAccountUpdatedAt: options.accounts[0].updatedAt,
      expectedCategoryUpdatedAt: category.updatedAt, accountId: options.accounts[0].id, categoryId: category.id,
      date: NOW, type: 1, amountCents: 123, note: '示例', tags: [], fundPurpose: null, isRefund: false, refundLinkedTxIds: [] };
    expect((await request(member, 'POST', writeURL, payload)).statusCode).toBe(409);
    expect((await request(owner, 'POST', writeURL, payload)).statusCode).toBe(201);
    const receipt = '/api/v1/financial-planning/operations/' + operationId;
    expect((await request(owner, 'GET', receipt)).statusCode).toBe(200);
    expect((await request(member, 'GET', receipt)).statusCode).toBe(404);
    expect((await request(member, 'GET', '/api/v1/accounts/balances')).json().totalBalanceCents).toBe(0);
  });

  it('replays an offline create without undoing deletion or double-counting a restored bill', async () => {
    const payload = await memberExpense();
    const url = '/api/v1/offline/transactions';
    const created = await request(member, 'POST', url, payload);
    expect(created.statusCode).toBe(201);
    const { id } = created.json();
    const detail = '/api/v1/transactions/' + id;
    const restore = '/api/v1/trash/' + id + '/restore';
    const receipt = '/api/v1/financial-planning/operations/' + payload.operationId;

    async function checkLedger(session: string, visible: boolean) {
      const expenseCents = visible ? payload.amountCents : 0;
      const entries = await request(session, 'GET', '/api/v1/ledger-entries');
      expect(entries.json()).toMatchObject({
        total: visible ? 1 : 0, items: visible ? [{ id }] : [], summary: { expenseCents },
      });
      const report = await request(session, 'GET', '/api/v1/stats/report?kind=month&month=2026-10');
      expect(report.json().summary).toMatchObject({ expenseCents, incomeCents: 0 });
      const balances = await request(session, 'GET', '/api/v1/accounts/balances');
      expect(balances.json().totalBalanceCents).toBe(visible ? -payload.amountCents : 0);
    }

    await checkLedger(member, true);
    expect((await request(member, 'DELETE', detail)).statusCode).toBe(204);
    await checkLedger(member, false);
    expect((await request(owner, 'GET', receipt)).statusCode).toBe(404);
    expect((await request(owner, 'POST', restore)).statusCode).toBe(404);
    expect((await request(owner, 'POST', url, payload)).statusCode).toBe(409);
    await checkLedger(owner, false);

    // A retry returns the original receipt. Only an explicit restore may bring the bill back.
    expect((await request(member, 'GET', receipt)).json().response).toEqual(created.json());
    expect((await request(member, 'POST', url, payload)).json()).toEqual(created.json());
    await checkLedger(member, false);
    expect((await request(member, 'POST', restore)).statusCode).toBe(200);
    expect((await request(member, 'POST', url, payload)).json()).toEqual(created.json());
    await checkLedger(member, true);
    expect((await request(owner, 'GET', detail)).statusCode).toBe(404);
  });

  it('isolates offline edits, source snapshots and receipts between accounts', async () => {
    const options = (await request(member, 'GET', '/api/v1/offline/bill-options')).json();
    const category = options.categories.find((item: { id: string }) => item.id === 'builtin-income-other');
    const bill = { accountId: options.accounts[0].id, categoryId: category.id, date: NOW, type: 1,
      amountCents: 900, note: '', tags: [], fundPurpose: null, isRefund: false, refundLinkedTxIds: [] };
    const id = (await request(member, 'POST', '/api/v1/transactions', bill)).json().id;
    const detail = '/api/v1/transactions/' + id + '?offlineEdit=1';
    const source = (await request(member, 'GET', detail)).json();
    expect(source.offlineEdit.userId).toBe(memberId);
    expect((await request(owner, 'GET', detail)).statusCode).toBe(404);
    const payload = { ...bill, operationId: randomUUID(), expectedUserId: memberId, amountCents: 1200,
      expectedAccountUpdatedAt: options.accounts[0].updatedAt, expectedCategoryUpdatedAt: category.updatedAt,
      expectedUpdatedAt: source.updatedAt, expectedEditRevision: source.offlineEdit.revision,
      expectedTransactionToken: source.offlineEdit.transactionToken, expectedFundPurposeRevision: source.fundPurposeRevision };
    const url = '/api/v1/offline/transactions/' + id;
    expect((await request(owner, 'PATCH', url, payload)).statusCode).toBe(409);
    expect((await request(member, 'PATCH', url, payload)).statusCode).toBe(200);
    const receipt = '/api/v1/financial-planning/operations/' + payload.operationId;
    expect((await request(member, 'GET', receipt)).json().response.id).toBe(id);
    expect((await request(owner, 'GET', receipt)).statusCode).toBe(404);
    expect((await request(member, 'GET', '/api/v1/accounts/balances')).json().totalBalanceCents).toBe(1200);
    expect((await request(owner, 'GET', '/api/v1/accounts/balances')).json().totalBalanceCents).toBe(0);
  });

  it('rejects a queued edit after a second session changes the bill and replays only confirmed writes after restart', async () => {
    const secondSession = await login('member');
    const read = async (url: string) => {
      const result = await request(member, 'GET', url);
      expect(result.statusCode).toBe(200);
      return result.json();
    };
    const create = await memberExpense();
    const url = '/api/v1/offline/transactions';
    const receipts = '/api/v1/financial-planning/operations/';
    const created = await request(member, 'POST', url, create);
    expect(created.statusCode).toBe(201);
    const { id } = created.json();
    const detail = '/api/v1/transactions/' + id;
    const edit = url + '/' + id;
    async function prepareEdit() {
      const source = await read(detail + '?offlineEdit=1');
      return {
        ...create, operationId: randomUUID(), amountCents: 2345, note: '核对后',
        expectedUpdatedAt: source.updatedAt, expectedEditRevision: source.offlineEdit.revision,
        expectedTransactionToken: source.offlineEdit.transactionToken, expectedFundPurposeRevision: source.fundPurposeRevision,
      };
    }
    const queued = await prepareEdit();
    const changed = await request(secondSession, 'PATCH', detail, { amountCents: 3400, note: '另一会话' });
    expect(changed.statusCode).toBe(200);

    await reopenDatabasesAndApp();
    const conflict = await request(member, 'PATCH', edit, queued);
    expect(conflict.statusCode).toBe(409);
    expect(conflict.json().error.code).toBe('FINANCIAL_SOURCE_CHANGED');
    expect((await request(member, 'GET', receipts + queued.operationId)).statusCode).toBe(404);
    expect(await read(detail)).toMatchObject({ id, amountCents: 3400, note: '另一会话' });
    expect((await read('/api/v1/accounts/balances')).totalBalanceCents).toBe(-3400);

    // Only a fresh review can produce a new write. Recover its result through the other session.
    const confirmed = await prepareEdit();
    expect((await request(member, 'PATCH', edit, confirmed)).statusCode).toBe(200);
    await reopenDatabasesAndApp();
    const lookup = receipts + confirmed.operationId;
    const receipt = await request(secondSession, 'GET', lookup);
    expect(receipt.statusCode).toBe(200);
    expect(receipt.json()).toMatchObject({
      method: 'PATCH', resource: edit, statusCode: 200, response: { id, amountCents: 2345, note: '核对后' },
    });
    expect((await request(owner, 'GET', lookup)).statusCode).toBe(404);
    expect((await request(owner, 'PATCH', edit, confirmed)).statusCode).toBe(409);
    const replayCreate = await request(member, 'POST', url, create);
    expect(replayCreate.statusCode).toBe(201);
    expect(replayCreate.json()).toEqual(created.json());
    const replayEdit = await request(member, 'PATCH', edit, confirmed);
    expect(replayEdit.statusCode).toBe(200);
    expect(replayEdit.json()).toEqual(receipt.json().response);
    expect(await read('/api/v1/ledger-entries')).toMatchObject({
      total: 1, items: [{ id, amountCents: 2345, note: '核对后' }], summary: { expenseCents: 2345 },
    });
    expect((await read('/api/v1/stats/monthly-report?month=2026-10')).summary.expenseCents).toBe(2345);
    expect((await read('/api/v1/accounts/balances')).totalBalanceCents).toBe(-2345);
    expect((await request(owner, 'GET', '/api/v1/ledger-entries')).json().total).toBe(0);
  });

  it('isolates categorized salary history and corrections between users', async () => {
    const ordinary = { type: 1, categoryId: 'builtin-income-other', accountId: 'builtin-default-account', date: NOW, amountCents: 100 };
    expect((await request(owner, 'POST', '/api/v1/transactions', ordinary)).statusCode).toBe(201);
    const wage = await request(member, 'POST', '/api/v1/transactions', { ...ordinary, categoryId: 'builtin-income-salary' });
    expect(wage.statusCode).toBe(201);
    expect((await request(member, 'GET', '/api/v1/ledger-entries?kind=salary')).json().total).toBe(1);
    expect((await request(owner, 'GET', '/api/v1/ledger-entries?kind=salary')).json().total).toBe(0);
    const config = (await request(member, 'GET', '/api/v1/financial-funds/config')).json().config;
    const source = await request(member, 'POST', '/api/v1/salaries', { operationId: randomUUID(), contractVersion: 1,
      expectedFundConfigRevision: config.revision, amountCents: 1000, accountId: ordinary.accountId, date: NOW });
    expect(source.statusCode).toBe(201);
    const salary = source.json();
    const payload = { ...ordinary, amountCents: salary.amountCents, isRefund: false, operationId: randomUUID(),
      expectedSalary: { amountCents: salary.amountCents, date: salary.date, note: salary.note, accountId: salary.accountId,
        updatedAt: salary.updatedAt, grantId: salary.fundGrant.grantId, grantRevision: salary.fundGrant.revision } };
    const path = '/api/v1/salaries/' + salary.id + '/correction';
    expect((await request(owner, 'POST', path, payload)).statusCode).toBe(404);
    expect((await request(member, 'POST', path, payload)).statusCode).toBe(201);
    expect((await request(owner, 'GET', '/api/v1/financial-planning/operations/' + payload.operationId)).statusCode).toBe(404);
    expect((await request(member, 'GET', '/api/v1/ledger-entries?kind=salary')).json().total).toBe(1);
  });

  it('isolates fixed expenses, candidates and matching receipts by authenticated user', async () => {
    const path = '/api/v1/recurring/fixed-expenses';
    const base = { type: 0, amountCents: 1000, categoryId: 'builtin-expense-other', accountId: 'builtin-default-account' };
    await request(member, 'POST', '/api/v1/recurring/rules', { ...base, name: '房租', frequency: 'monthly', anchorDate: NOW });
    await request(member, 'POST', '/api/v1/transactions', { ...base, date: NOW });
    await request(member, 'POST', path + '/actions', { action: 'generate', expectedUserId: memberId, operationId: randomUUID() });
    const item = (await request(member, 'GET', path)).json().occurrences[0];
    const url = path + '/candidates?occurrenceId=' + item.id;
    const source = (await request(member, 'GET', url)).json().items[0];
    expect((await request(owner, 'GET', path)).json()).toMatchObject({ userId: ownerId, items: [], occurrences: [] });
    expect((await request(owner, 'GET', url)).statusCode).toBe(404);
    const input = { action: 'match', operationId: randomUUID(), expectedUserId: memberId,
      occurrenceId: item.id, expectedUpdatedAt: item.updatedAt, source };
    expect((await request(owner, 'POST', path + '/actions', input)).statusCode).toBe(409);
    expect((await request(member, 'POST', path + '/actions', input)).statusCode).toBe(201);
    expect((await request(owner, 'GET', '/api/v1/financial-planning/operations/' + input.operationId)).statusCode).toBe(404);
    expect((await request(member, 'GET', path)).json().actualCents).toBe(1000);
  });

  it('isolates savings targets, manual progress, settings and receipts', async () => {
    const path = '/api/v1/financial-goals';
    const operationId = randomUUID();
    const payload = { expectedUserId: memberId, operationId, expectedRevision: 0, openingAt: NOW,
      openingCents: 100, targetCents: 200, dueDay: '2027-01-31', reminderDays: 7 };
    expect((await request(member, 'PUT', path + '/target', payload)).statusCode).toBe(200);
    expect((await request(owner, 'PUT', path + '/target', payload)).statusCode).toBe(409);
    expect((await request(owner, 'GET', path)).json()).toMatchObject({
      userId: ownerId, savings: null, revision: 0, opening: { reserve: null },
    });
    expect((await request(owner, 'GET', path + '/operations/' + operationId)).statusCode).toBe(404);
    expect((await request(member, 'GET', path + '/operations/' + operationId)).statusCode).toBe(200);
    expect((await request(member, 'GET', path)).json()).toMatchObject({
      userId: memberId, savings: { gapCents: 100, reminderDays: 7 }, revision: 1,
    });
  });

  it('isolates installment options, plans, actions and operation receipts', async () => {
    const path = '/api/v1/installments';
    const card = (await request(member, 'POST', '/api/v1/accounts', { name: '示例卡', type: 2, initialBalanceCents: 0 })).json();
    const setup = { expectedRevision: 0, expectedUpdatedAt: card.updatedAt, statementDay: 25, dueDay: 10, reminderDays: null };
    expect((await request(member, 'PUT', '/api/v1/accounts/' + card.id + '/credit-card', setup)).statusCode).toBe(200);
    const purchase = { accountId: card.id, type: 0, categoryId: 'builtin-expense-other', amountCents: 10001, date: NOW };
    expect((await request(member, 'POST', '/api/v1/transactions', purchase)).statusCode).toBe(201);
    const source = (await request(member, 'GET', path + '/options')).json().items[0];
    const input = { expectedUserId: memberId, source, operationId: randomUUID(), periods: 3, feeCents: 5 };
    const result = await request(member, 'POST', path, input);
    expect(result.statusCode).toBe(201);
    expect((await request(owner, 'GET', path)).json().items).toEqual([]);
    expect((await request(owner, 'GET', path + '/options')).json().items).toEqual([]);
    expect((await request(owner, 'GET', '/api/v1/financial-planning/operations/' + input.operationId)).statusCode).toBe(404);
    const action = { operationId: randomUUID(), expectedUserId: ownerId, expectedRevision: 0, expectedRefundCents: 0, action: 'cancel' };
    expect((await request(owner, 'POST', path + '/' + result.json().planId + '/actions', action)).statusCode).toBe(404);
    expect((await request(member, 'GET', path)).json().items).toHaveLength(1);
  });

  it('isolates investment events, values, cash and receipts by authenticated user', async () => {
    const path = '/api/v1/investments';
    const account = (await request(member, 'GET', path)).json().accounts[0];
    const input = { accountId: account.id, expectedUserId: memberId, expectedAccountUpdatedAt: account.updatedAt,
      date: NOW, kind: 'buy', name: '示例组合', quantityMicros: 1000000, amountCents: 200, feeCents: 1,
      priceCents: 0, operationId: randomUUID(), expectedRevision: 0 };
    expect((await request(member, 'POST', path, input)).statusCode).toBe(201);
    expect((await request(owner, 'POST', path, input)).statusCode).toBe(409);
    expect((await request(owner, 'GET', path)).json()).toMatchObject({ userId: ownerId, items: [], revision: 0 });
    expect((await request(owner, 'GET', '/api/v1/accounts/balances')).json().investmentValueCents).toBeUndefined();
    expect((await request(member, 'GET', '/api/v1/accounts/balances')).json()).toMatchObject({
      investmentValueCents: 201, items: [{ investmentCashCents: -201 }],
    });
    expect((await request(owner, 'GET', '/api/v1/financial-planning/operations/' + input.operationId)).statusCode).toBe(404);
  });

  it('isolates loan positions, events and receipts by authenticated user', async () => {
    const path = '/api/v1/loans';
    const account = (await request(member, 'GET', path)).json().accounts[0];
    const body = { accountId: account.id, expectedUserId: memberId, expectedAccountUpdatedAt: account.updatedAt,
      date: NOW - 100, principalCents: 50000, operationId: randomUUID() };
    const created = await request(member, 'POST', path, { ...body, direction: 'lend', counterparty: '示例甲' });
    expect(created.statusCode).toBe(201);
    const own = (await request(owner, 'GET', path)).json();
    expect(own).toMatchObject({ items: [], receivableCents: 0, payableCents: 0 });
    expect((await request(owner, 'GET', '/api/v1/financial-planning/operations/' + body.operationId)).statusCode).toBe(404);
    const pay = { ...body, operationId: randomUUID(), expectedRevision: 0, interestCents: 0,
      accountId: own.accounts[0].id, expectedAccountUpdatedAt: own.accounts[0].updatedAt };
    const target = path + '/' + created.json().loanId + '/repayments';
    expect((await request(owner, 'POST', target, pay)).statusCode).toBe(409);
    expect((await request(owner, 'POST', target, { ...pay, expectedUserId: ownerId })).statusCode).toBe(404);
    expect((await request(member, 'GET', path)).json().receivableCents).toBe(50000);
  });

  it('isolates credit card statements, settings and reminders by ledger', async () => {
    const created = await request(member, 'POST', '/api/v1/accounts', { name: '示例卡', type: 2, initialBalanceCents: -1200 });
    expect(created.statusCode).toBe(201);
    const { id, updatedAt } = created.json();
    const list = '/api/v1/accounts/credit-cards';
    const write = '/api/v1/accounts/' + id + '/credit-card';
    const body = { expectedRevision: 0, expectedUpdatedAt: updatedAt, statementDay: 20, dueDay: 5, reminderDays: 3 };
    expect((await request(owner, 'PUT', write, body)).statusCode).toBe(404);
    expect((await request(member, 'PUT', write, body)).statusCode).toBe(200);
    expect((await request(owner, 'GET', list)).json().items).toEqual([]);
    expect((await request(owner, 'GET', list + '?accountId=' + id)).statusCode).toBe(404);
    expect((await request(member, 'GET', list)).json().items).toMatchObject([
      { accountId: id, revision: 1, summary: { openingDueCents: 1200 } },
    ]);
  });

  it('keeps spending alerts, settings, original bills and dismissals in the signed-in ledger', async () => {
    const path = '/api/v1/spending-alerts';
    const bill = { date: NOW, type: 0, amountCents: 100_000, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account' };
    const created = (await request(member, 'POST', '/api/v1/transactions', bill)).json();
    const userPage = (await request(member, 'GET', path)).json();
    expect(userPage).toMatchObject({ userId: memberId, total: 1, items: [{ transactions: [{ id: created.id }] }] });
    expect((await request(owner, 'GET', path)).json()).toMatchObject({ userId: ownerId, total: 0, items: [] });
    expect((await request(owner, 'GET', '/api/v1/transactions/' + created.id)).statusCode).toBe(404);
    const body = { expectedUserId: memberId, month: userPage.month, expectedRevision: 0 };
    const settings = { ...userPage.settings, enabled: false };
    const alertId = userPage.items[0].id;
    expect((await request(owner, 'PUT', path + '/settings', { ...body, settings })).statusCode).toBe(409);
    expect((await request(owner, 'PUT', path + '/ignore', { ...body, alertId })).statusCode).toBe(409);
    expect((await request(owner, 'PUT', path + '/ignore', { ...body, expectedUserId: ownerId, alertId })).statusCode).toBe(409);
    expect((await request(member, 'PUT', path + '/ignore', { ...body, alertId })).json()).toMatchObject({ total: 0, revision: 1 });
    expect((await request(member, 'PUT', path + '/settings', { ...body, expectedRevision: 1, settings })).statusCode).toBe(200);
    expect((await request(owner, 'POST', '/api/v1/transactions', bill)).statusCode).toBe(201);
    expect((await request(owner, 'GET', path)).json()).toMatchObject({ total: 1, revision: 0, settings: { enabled: true } });
    expect((await request(member, 'GET', path)).json()).toMatchObject({ total: 0, revision: 2, settings });
    expect((await request(member, 'GET', '/api/v1/accounts/balances')).json().totalBalanceCents).toBe(-100_000);
  });

  it('isolates budget recommendations, confirmations and receipts by login and private ledger', async () => {
    const path = '/api/v1/budget/suggestions';
    for (const index of [6, 7, 8]) {
      const bill = { date: new Date(2026, index, 5).getTime(), type: 0, amountCents: 4321,
        categoryId: 'builtin-expense-food', accountId: 'builtin-default-account' };
      expect((await request(member, 'POST', '/api/v1/transactions', bill)).statusCode).toBe(201);
    }
    const page = (await request(member, 'GET', path)).json();
    expect(page.options).toEqual([{ choice: 'mean', referenceCents: 4321, totalCents: 4321 }]);
    expect((await request(owner, 'GET', path)).json().options).toEqual([]);
    const scope = { expectedUserId: memberId, month: page.month, revision: page.revision };
    const body = { ...scope, operationId: randomUUID(), choice: 'mean', expectedRevision: 0,
      categoryTotalCents: 0, totalCents: 4321 };
    expect((await request(member, 'PUT', path, body)).statusCode).toBe(200);
    for (const expectedUserId of [memberId, ownerId]) {
      expect((await request(owner, 'PUT', path, { ...body, expectedUserId })).statusCode).toBe(409);
      expect((await request(owner, 'POST', '/api/v1/ai/budget-suggestions', { ...scope, expectedUserId })).statusCode).toBe(409);
    }
    expect((await request(owner, 'GET', '/api/v1/financial-planning/operations/' + body.operationId)).statusCode).toBe(404);
    expect((await request(owner, 'GET', '/api/v1/budget/monthly')).json().revision).toBe(0);
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it('reads spending health from the current private ledger only, without AI or writes', async () => {
    const month = '2026-10';
    const path = '/api/v1/stats/spending-health?month=' + month;
    await request(member, 'POST', '/api/v1/transactions', { date: NOW, type: 0, amountCents: 4321,
      categoryId: 'builtin-expense-food', accountId: 'builtin-default-account' });
    await request(member, 'PUT', '/api/v1/budget/monthly', { month, expectedRevision: 0, totalCents: 5000, categories: [] });
    const data = (await request(member, 'GET', path)).json();
    expect(data.userId).toBe(memberId);
    expect(data.points.at(-1)).toMatchObject({ expenseCents: 4321, budget: { remainingCents: 679 },
      liabilities: { changeCents: 4321 } });
    const empty = (await request(owner, 'GET', path)).json();
    expect(empty.userId).toBe(ownerId);
    expect(empty.points.at(-1)).toMatchObject({ expenseCents: 0, budget: null, liabilities: { changeCents: 0 } });
    expect((await request(owner, 'GET', path + '&userId=' + memberId)).statusCode).toBe(400);
    expect((await request(member, 'GET', '/api/v1/accounts/balances')).json().totalBalanceCents).toBe(-4321);
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it('isolates monthly reports, budget deviations and selected evidence between personal ledgers', async () => {
    const month = '2026-10';
    const path = '/api/v1/stats/monthly-report?month=' + month;
    await request(member, 'POST', '/api/v1/transactions', { date: NOW, type: 0, amountCents: 4321,
      categoryId: 'builtin-expense-food', accountId: 'builtin-default-account' });
    await request(member, 'PUT', '/api/v1/budget/monthly', { month, expectedRevision: 0, totalCents: 5000, categories: [] });
    const report = (await request(member, 'GET', path)).json();
    expect(report).toMatchObject({ userId: memberId, summary: { expenseCents: 4321 }, budget: { remainingCents: 679 } });
    expect((await request(owner, 'GET', path)).json()).toMatchObject({ userId: ownerId, activeDays: 0, budget: null });
    for (const expectedUserId of [ownerId, memberId]) {
      const res = await request(owner, 'POST', '/api/v1/ai/monthly-report', { month, expectedUserId, revision: report.revision });
      expect(res.statusCode).toBe(409);
    }
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it('binds personal spending analysis, exact pages and AI confirmation to the session ledger', async () => {
    const path = '/api/v1/stats/spending-habits';
    const bill = { date: NOW, type: 0, amountCents: 4321, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account' };
    const id = (await request(member, 'POST', '/api/v1/transactions', bill)).json().id;
    const report = (await request(member, 'GET', path + '?kind=month')).json();
    const other = (await request(owner, 'GET', path + '?kind=month')).json();
    expect(report).toMatchObject({ userId: memberId, total: { current: { amountCents: 4321 } } });
    expect(other).toMatchObject({ userId: ownerId, total: { current: { count: 0 } } });
    const page = path + '/entries?kind=month&group=all&side=current&at=' + NOW + '&revision=' + report.revision;
    expect((await request(member, 'GET', page)).json().items[0].id).toBe(id);
    expect((await request(owner, 'GET', page)).statusCode).toBe(409);
    for (const expectedUserId of [memberId, ownerId]) {
      const result = await request(owner, 'POST', '/api/v1/ai/spending-habits', {
        expectedUserId, kind: 'month', at: NOW, revision: report.revision,
      });
      expect(result.statusCode).toBe(409);
    }
    expect(fetchImpl).not.toHaveBeenCalled();
  });

  it('isolates annual coverage and net asset changes even with identical default account IDs', async () => {
    const url = '/api/v1/stats/report?kind=year&accountId=builtin-default-account';
    const bill = await request(member, 'POST', '/api/v1/transactions', {
      type: 0, accountId: 'builtin-default-account', amountCents: 4321, date: NOW, categoryId: 'builtin-expense-food',
    });
    expect(bill.statusCode).toBe(201);
    expect((await request(owner, 'GET', url)).json()).toMatchObject({ summary: { expenseCents: 0 },
      annual: { recordedMonths: 0, netAssets: { changeCents: 0 } } });
    expect((await request(member, 'GET', url)).json()).toMatchObject({ summary: { expenseCents: 4321 },
      annual: { recordedMonths: 1, netAssets: { changeCents: -4321 } } });
  });

  it('isolates net asset history and account contribution filters between users', async () => {
    const ownAccount = await request(owner, 'POST', '/api/v1/accounts', { name: '示例甲账户', type: 1, initialBalanceCents: 123400 });
    const memberAccount = await request(member, 'POST', '/api/v1/accounts', { name: '示例乙账户', type: 1, initialBalanceCents: 50000 });
    expect(ownAccount.statusCode).toBe(201);
    expect(memberAccount.statusCode).toBe(201);
    const path = '/api/v1/accounts/net-asset-history?months=2';
    const ownHistory = await request(owner, 'GET', path);
    const memberHistory = await request(member, 'GET', path);
    expect(ownHistory.statusCode).toBe(200);
    expect(memberHistory.statusCode).toBe(200);
    expect(ownHistory.json().current.netCents).toBe(123400);
    expect(memberHistory.json().current.netCents).toBe(50000);
    expect(ownHistory.body).not.toContain(memberAccount.json().id);
    expect(memberHistory.body).not.toContain(ownAccount.json().id);
    expect((await request(owner, 'GET', path + '&accountId=' + memberAccount.json().id)).statusCode).toBe(404);
    expect((await request(member, 'GET', path + '&accountId=' + ownAccount.json().id)).statusCode).toBe(404);
  });

  it('binds offline transfer confirmation and recovery to the originating member', async () => {
    const bank = await request(member, 'POST', '/api/v1/accounts', { name: '备用账户', type: 1, initialBalanceCents: 0 });
    expect(bank.statusCode).toBe(201);
    const choices = (await request(member, 'GET', '/api/v1/offline/bill-options')).json();
    const from = choices.accounts.find((row: { id: string }) => row.id === 'builtin-default-account');
    const payload = { operationId: randomUUID(), expectedUserId: memberId, fromAccountId: from.id,
      expectedFromAccountUpdatedAt: from.updatedAt, toAccountId: bank.json().id,
      expectedToAccountUpdatedAt: bank.json().updatedAt, date: NOW, amountCents: 123, note: '备用金' };
    const url = '/api/v1/offline/transfers';
    expect((await request(owner, 'POST', url, payload)).statusCode).toBe(409);
    const posted = await request(member, 'POST', url, payload);
    expect(posted.statusCode).toBe(201);
    const receipt = '/api/v1/financial-planning/operations/' + payload.operationId;
    expect((await request(owner, 'GET', receipt)).statusCode).toBe(404);
    expect((await request(member, 'GET', receipt)).json().response).toEqual(posted.json());
    expect((await request(owner, 'GET', '/api/v1/transfers')).json().total).toBe(0);
    expect((await request(member, 'GET', '/api/v1/transfers')).json().total).toBe(1);
  });

  it('recovers the member transfer once after reopening the ledger without sharing receipts', async () => {
    const capabilities = '/api/v1/transfers/capabilities';
    expect((await request(member, 'GET', capabilities)).json()).toEqual({ operationVersion: 1, userId: memberId });
    expect((await request(owner, 'GET', capabilities)).json()).toEqual({ operationVersion: 1, userId: ownerId });
    const bank = await request(member, 'POST', '/api/v1/accounts', { name: '备用账户', type: 1, initialBalanceCents: 0 });
    expect(bank.statusCode).toBe(201);
    const body = { fromAccountId: 'builtin-default-account', toAccountId: bank.json().id,
      amountCents: 1_000, date: NOW - 1000, operationId: randomUUID() };
    const url = '/api/v1/transfers';
    const created = await request(member, 'POST', url, body);
    expect(created.statusCode).toBe(201);
    await app.close();
    await startApp();
    const lookup = '/api/v1/financial-planning/operations/' + body.operationId;
    const foreign = await request(owner, 'GET', lookup);
    expect(foreign.statusCode).toBe(404);
    expect(foreign.body).not.toContain(created.json().id);
    const receipt = await request(member, 'GET', lookup);
    expect(receipt.statusCode).toBe(200);
    expect(receipt.json().response).toEqual(created.json());
    expect((await request(member, 'POST', url, body)).json()).toEqual(created.json());
    expect((await request(member, 'GET', url)).json().total).toBe(1);
    expect((await request(owner, 'GET', url)).json().total).toBe(0);
  });

  it('keeps shared refunds and their original expense amounts in the issuing ledger', async () => {
    const path = '/api/v1/transactions';
    const sourceIds: string[] = [];
    for (const amountCents of [6000, 4000]) {
      const source = await request(member, 'POST', path, {
        type: 0, amountCents, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account', date: NOW - 1000,
      });
      expect(source.statusCode).toBe(201);
      sourceIds.push((source.json() as { id: string }).id);
    }
    const body = {
      type: 1, amountCents: 3000, categoryId: 'builtin-income-refund', accountId: 'builtin-default-account',
      date: NOW, isRefund: true, refundLinkedTxIds: sourceIds,
    };
    expect((await request(owner, 'POST', path, body)).statusCode).toBe(400);
    const receipt = await request(member, 'POST', path, body);
    expect(receipt.statusCode).toBe(201);
    const id = (receipt.json() as { id: string }).id;
    for (const source of sourceIds) {
      expect((await request(member, 'GET', `${path}/${source}`)).json()).toMatchObject({
        refundSummary: { hasSharedRefund: true, remainingRefundableCents: null },
        refundDetails: [{ id, originalCount: 2, attributedCents: null }],
      });
      expect((await request(owner, 'GET', `${path}/${source}`)).statusCode).toBe(404);
    }
    expect((await request(owner, 'GET', `/api/v1/financial-planning/refunds/${id}`)).statusCode).toBe(404);
    expect((await request(member, 'GET', '/api/v1/ledger-entries')).json()).toMatchObject({
      total: 3, summary: { expenseCents: 10_000, incomeCents: 3000, refundIncomeCents: 3000 },
    });
    expect((await request(owner, 'GET', '/api/v1/ledger-entries')).json()).toMatchObject({
      total: 0, items: [], summary: { expenseCents: 0, incomeCents: 0, refundIncomeCents: 0 },
    });
    const calendar = '/api/v1/ledger-entries/daily-summary?timeZone=Asia/Shanghai&from=' + (NOW - 1000) + '&to=' + (NOW + 1);
    expect((await request(member, 'GET', calendar)).json().items).toMatchObject([
      { expenseCents: 10_000, incomeCents: 3000, count: 3 },
    ]);
    expect((await request(owner, 'GET', calendar)).json().items).toEqual([]);
    for (const [session, netConsumptionCents, refundIncomeCents] of [[member, 7000, 3000], [owner, 0, 0]] as const) {
      const expected = { netConsumptionCents, refundIncomeCents, ordinaryIncomeCents: 0, incomeExcludingRefundsCents: 0 };
      const report = await request(session, 'GET', '/api/v1/stats/report?kind=month&month=2026-10');
      const home = await request(session, 'GET', '/api/v1/stats/monthly-trend?months=1&endMonth=2026-10');
      expect(report.json().summary).toMatchObject(expected);
      expect(home.json().items).toMatchObject([expected]);
    }
    expect((await request(owner, 'GET', path)).json()).toMatchObject({ total: 0 });
  });

  it('isolates account status, usage and balance data by ledger', async () => {
    const created = await request(owner, 'POST', '/api/v1/accounts', { name: '备用卡', type: 1, initialBalanceCents: 100 });
    const { id, updatedAt } = created.json();
    const path = `/api/v1/accounts/${id}`;
    const disable = { disabled: true, expectedUpdatedAt: updatedAt };
    expect((await request(member, 'POST', path + '/status', disable)).statusCode).toBe(404);
    expect((await request(member, 'GET', path + '/usage')).statusCode).toBe(404);
    expect((await request(owner, 'POST', path + '/status', disable)).statusCode).toBe(200);
    expect((await request(owner, 'GET', '/api/v1/accounts/balances')).json().totalBalanceCents).toBe(100);
    expect((await request(member, 'GET', '/api/v1/accounts/balances')).json().totalBalanceCents).toBe(0);
    expect((await request(member, 'GET', '/api/v1/accounts?includeDeleted=true')).body).not.toContain(id);
  });

  it('keeps public health and signed-in/out unknown-route contracts', async () => {
    expect((await app.inject({ method: 'GET', url: '/api/v1/health' })).statusCode).toBe(200);
    expect((await app.inject({ method: 'GET', url: '/' })).statusCode).toBe(404);
    expect((await app.inject({ method: 'GET', url: '/api/v1/unknown' })).statusCode).toBe(401);
    expect((await request(member, 'GET', '/api/v1/unknown')).statusCode).toBe(404);
  });

  it('isolates ledger lists, direct IDs, mutations, nested references, exports and repeated builtin IDs', async () => {
    const created = await request(owner, 'POST', '/api/v1/transactions', {
      type: 0, amountCents: 12345, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account', date: NOW - 1000, note: 'owner-private-note',
    });
    expect(created.statusCode, created.body).toBe(201);
    const transactionId = (created.json() as { id: string }).id;
    expect((await request(member, 'GET', '/api/v1/transactions')).body).not.toContain('owner-private-note');
    for (const method of ['GET', 'PATCH', 'DELETE'] as const) {
      const result = await request(member, method, `/api/v1/transactions/${transactionId}`, method === 'PATCH' ? { note: 'attack' } : undefined);
      expect(result.statusCode, result.body).toBe(404);
    }
    expect((await request(member, 'GET', '/api/v1/export/transactions.csv')).body).not.toContain('owner-private-note');
    expect((await request(owner, 'GET', '/api/v1/export/transactions.csv')).body).toContain('owner-private-note');
    const category = await request(owner, 'POST', '/api/v1/categories', { name: 'owner-private-category', type: 0 });
    expect(category.statusCode, category.body).toBe(201);
    const categoryId = (category.json() as { id: string }).id;
    const foreignReference = await request(member, 'POST', '/api/v1/transactions', {
      type: 0, amountCents: 100, categoryId, accountId: 'builtin-default-account', date: NOW - 1000,
    });
    expect(foreignReference.statusCode).toBeGreaterThanOrEqual(400);
    expect((await request(member, 'GET', '/api/v1/categories')).body).not.toContain('owner-private-category');
    const rename = await request(member, 'PATCH', '/api/v1/accounts/builtin-default-account', { name: 'member-private-wallet' });
    expect(rename.statusCode, rename.body).toBe(200);
    expect((await request(owner, 'GET', '/api/v1/accounts')).body).not.toContain('member-private-wallet');
    expect((await request(member, 'GET', '/api/v1/accounts')).body).toContain('member-private-wallet');
  });

  it('keeps AI settings and conversation/import/generation resources private', async () => {
    const ai = await request(owner, 'PUT', '/api/v1/ai/config', {
      enabled: true, mode: 'chat-completions', name: 'private provider', url: 'https://provider.test/v1/chat/completions',
      method: 'POST', model: 'owner-private-model', timeoutMs: 5000, headers: {}, auth: { kind: 'bearer' },
      bodyTemplate: null, responsePath: 'choices[0].message.content', secret: 'owner-private-secret',
    });
    expect(ai.statusCode, ai.body).toBe(200);
    expect((await request(owner, 'GET', '/api/v1/ai/config')).body).toContain('owner-private-model');
    const memberConfig = await request(member, 'GET', '/api/v1/ai/config');
    expect(memberConfig.statusCode, memberConfig.body).toBe(200);
    expect(memberConfig.body).not.toContain('owner-private-model');
    expect(memberConfig.body).not.toContain('owner-private-secret');
    const conversation = await request(owner, 'POST', '/api/v1/assistant/conversations', { title: 'owner-private-conversation' });
    expect(conversation.statusCode, conversation.body).toBe(200);
    const id = (conversation.json() as { id: string }).id;
    expect((await request(member, 'GET', '/api/v1/assistant/conversations')).body).not.toContain(id);
    for (const suffix of ['/messages', '/generations?limit=1', '/import-batches/missing', '/generations/missing/events']) {
      const response = await request(member, 'GET', `/api/v1/assistant/conversations/${id}${suffix}`);
      expect(response.statusCode, `${suffix}: ${response.body}`).toBe(404);
    }
    const cancel = await request(member, 'POST', `/api/v1/assistant/conversations/${id}/generations/missing/cancel`);
    expect(cancel.statusCode, cancel.body).toBe(404);
    const batch = await request(owner, 'POST', `/api/v1/assistant/conversations/${id}/import-batches`, {
      clientRequestId: 'private-batch', analyse: false,
      files: [{ fileName: 'private-bill.csv', source: 'auto', fileBase64: readFileSync(new URL('./fixtures/wechat-bill-sample.csv', import.meta.url)).toString('base64') }],
    });
    expect(batch.statusCode, batch.body).toBe(201);
    const batchId = (batch.json() as { batch: { batchId: string } }).batch.batchId;
    expect((await request(owner, 'GET', `/api/v1/assistant/conversations/${id}/import-batches/${batchId}`)).statusCode).toBe(200);
    expect((await request(member, 'GET', `/api/v1/assistant/conversations/${id}/import-batches/${batchId}`)).statusCode).toBe(404);
  });

  it('isolates budget, statistics, transfers, trash, recurring, planning, goals and fund service graphs', async () => {
    const settings = await request(owner, 'PUT', '/api/v1/settings', { cycleStartDay: 3 });
    expect(settings.statusCode, settings.body).toBe(200);
    expect((await request(member, 'GET', '/api/v1/settings')).json()).toMatchObject({ cycleStartDay: null });

    const bill = await request(owner, 'POST', '/api/v1/transactions', {
      type: 0, amountCents: 12345, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account', date: NOW - 1000, note: 'matrix-private-bill',
    });
    expect(bill.statusCode, bill.body).toBe(201);
    const billId = (bill.json() as { id: string }).id;
    const trend = '/api/v1/stats/monthly-trend?months=1&endMonth=2026-10';
    expect((await request(owner, 'GET', trend)).body).toContain('12345');
    expect((await request(member, 'GET', trend)).body).not.toContain('12345');
    expect((await request(owner, 'DELETE', `/api/v1/transactions/${billId}`)).statusCode).toBe(204);
    expect((await request(owner, 'GET', '/api/v1/trash')).body).toContain('matrix-private-bill');
    expect((await request(member, 'GET', '/api/v1/trash')).body).not.toContain('matrix-private-bill');
    expect((await request(member, 'POST', `/api/v1/trash/${billId}/restore`)).statusCode).toBe(404);

    const account = await request(owner, 'POST', '/api/v1/accounts', { name: 'matrix-private-account', type: 1, initialBalanceCents: 0 });
    expect(account.statusCode, account.body).toBe(201);
    const accountId = (account.json() as { id: string }).id;
    const transferBody = { fromAccountId: 'builtin-default-account', toAccountId: accountId, amountCents: 100, date: NOW - 1000, note: 'matrix-private-transfer' };
    const transfer = await request(owner, 'POST', '/api/v1/transfers', transferBody);
    expect(transfer.statusCode, transfer.body).toBe(201);
    expect((await request(member, 'GET', '/api/v1/transfers')).body).not.toContain('matrix-private-transfer');
    expect((await request(member, 'GET', `/api/v1/transfers/${(transfer.json() as { id: string }).id}`)).statusCode).toBe(404);
    expect((await request(member, 'POST', '/api/v1/transfers', transferBody)).statusCode).toBe(400);

    const rule = await request(owner, 'POST', '/api/v1/recurring/rules', {
      name: 'matrix-private-rule', type: 0, amountCents: 100, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account', frequency: 'monthly', anchorDate: NOW - 86400000,
    });
    expect(rule.statusCode, rule.body).toBe(201);
    const ruleId = (rule.json() as { id: string }).id;
    expect((await request(member, 'GET', '/api/v1/recurring/rules')).body).not.toContain(ruleId);
    expect((await request(member, 'PATCH', `/api/v1/recurring/rules/${ruleId}`, { name: 'attack' })).statusCode).toBe(404);

    const planning = await request(owner, 'PUT', '/api/v1/financial-planning/config', {
      operationId: randomUUID(), expectedRevision: 0, enabled: true,
      ratiosBps: { growth: 2500, reserve: 1500, essentials: 5000, joy: 1000 },
      essentialMonthlyCents: 76543, targetMonths: 5, cycle: { kind: 'natural-month' }, timeZone: 'UTC',
    });
    expect(planning.statusCode, planning.body).toBe(200);
    expect((await request(owner, 'GET', '/api/v1/financial-planning/config')).body).toContain('76543');
    expect((await request(member, 'GET', '/api/v1/financial-planning/config')).body).not.toContain('76543');

    const opening = await request(owner, 'PUT', '/api/v1/financial-goals/opening', {
      goal: 'reserve', openingCents: 54321, openingAt: NOW - 86400000, expectedRevision: 0, operationId: randomUUID(),
    });
    expect(opening.statusCode, opening.body).toBe(200);
    expect((await request(owner, 'GET', '/api/v1/financial-goals')).body).toContain('54321');
    expect((await request(member, 'GET', '/api/v1/financial-goals')).body).not.toContain('54321');

    const operationId = randomUUID();
    const ownerRatios = { growth: 1000, reserve: 1000, essentials: 7000, joy: 1000 };
    const memberRatios = { growth: 3000, reserve: 2000, essentials: 4000, joy: 1000 };
    for (const [cookie, ratiosBps] of [[owner, ownerRatios], [member, memberRatios]] as const) {
      const saved = await request(cookie, 'PUT', '/api/v1/financial-funds/config', { operationId, expectedRevision: 0, ratiosBps, timeZone: 'UTC' });
      expect(saved.statusCode, saved.body).toBe(200);
    }
    expect((await request(owner, 'GET', '/api/v1/financial-funds/config')).json()).toMatchObject({ config: { revision: 1, ratiosBps: ownerRatios } });
    expect((await request(member, 'GET', '/api/v1/financial-funds/config')).json()).toMatchObject({ config: { revision: 1, ratiosBps: memberRatios } });
  });

  it('uses the immutable member actor for purpose-bearing edits and confirmed assistant writes after credentials leave the ledger', async () => {
    const created = await request(member, 'POST', '/api/v1/transactions', {
      type: 0, amountCents: 1000, categoryId: 'builtin-expense-food', accountId: 'builtin-default-account', date: NOW - 1000, fundPurpose: 'reserve',
    });
    expect(created.statusCode, created.body).toBe(201);
    const id = (created.json() as { id: string }).id;
    const edited = await request(member, 'PATCH', `/api/v1/transactions/${id}`, { note: 'member-edit' });
    expect(edited.statusCode, edited.body).toBe(200);
    const configured = await request(member, 'PUT', '/api/v1/ai/config', {
      enabled: true, mode: 'chat-completions', name: 'member provider', url: 'https://provider.test/v1/chat/completions',
      method: 'POST', model: 'member-model', timeoutMs: 5000, headers: {}, auth: { kind: 'bearer' },
      bodyTemplate: null, responsePath: 'choices[0].message.content', secret: 'member-secret',
    });
    expect(configured.statusCode, configured.body).toBe(200);
    fetchImpl.mockImplementation(async () => Response.json({ choices: [{ message: { content: JSON.stringify({
      message: 'Please confirm', toolCall: { name: 'transaction.update', arguments: { id, changes: { note: 'assistant-member-write' } } },
    }) } }] }));
    const conversation = (await request(member, 'POST', '/api/v1/assistant/conversations', {})).json() as { id: string };
    const preview = await request(member, 'POST', `/api/v1/assistant/conversations/${conversation.id}/messages`, { text: 'change the note' });
    expect(preview.statusCode, preview.body).toBe(200);
    const last = (preview.json() as { items: { kind: string; content: { card: { actionId: string } } }[] }).items.at(-1)!;
    expect(last.kind, preview.body).toBe('tool-card');
    const confirmed = await request(member, 'POST', `/api/v1/assistant/actions/${last.content.card.actionId}/confirm`, {});
    expect(confirmed.statusCode, confirmed.body).toBe(200);
    expect((await request(member, 'GET', `/api/v1/transactions/${id}`)).json()).toMatchObject({ note: 'assistant-member-write', fundPurpose: 'reserve' });
    fetchImpl.mockImplementation(async () => Response.json({ choices: [{ message: { content: JSON.stringify({
      message: 'Confirm allocated income', toolCall: { name: 'salary.create', arguments: {
        amountCents: 56789, accountId: 'builtin-default-account', date: NOW - 1000, expectedFundConfigRevision: 0,
      } },
    }) } }] }));
    const salaryPreview = await request(member, 'POST', `/api/v1/assistant/conversations/${conversation.id}/messages`, { text: 'allocate income' });
    const salaryCard = salaryPreview.json().items.at(-1).content.card as { actionId: string };
    expect(salaryCard, salaryPreview.body).toBeDefined();
    expect((await request(member, 'GET', '/api/v1/salaries')).json().items).toHaveLength(0);
    for (const action of ['confirm', 'cancel']) {
      expect((await request(owner, 'POST', `/api/v1/assistant/actions/${salaryCard.actionId}/${action}`, {})).statusCode).toBe(404);
    }
    for (let attempt = 0; attempt < 2; attempt++) {
      const result = await request(member, 'POST', `/api/v1/assistant/actions/${salaryCard.actionId}/confirm`, {});
      expect(result.statusCode, result.body).toBe(200);
    }
    expect((await request(member, 'GET', '/api/v1/salaries')).json().items).toHaveLength(1);
    expect((await request(owner, 'GET', '/api/v1/salaries')).json().items).toHaveLength(0);
    const ledger = identity.getLedger(memberId)!;
    const check = openDatabase({ ...config, ...ledger });
    expect(check.prepare('SELECT actor_id FROM financial_fund_purpose_events WHERE transaction_id = ?').get(id)).toEqual({ actor_id: memberId });
    expect(check.prepare('SELECT COUNT(*) AS n FROM users').get()).toEqual({ n: 0 });
    expect(check.prepare('SELECT actor_id FROM financial_fund_grant_revisions').get()).toEqual({ actor_id: memberId });
    closeDatabase(check);
  });

  it('isolates inventory cost settings, versions and creation receipts between users', async () => {
    const root = '/api/v1/items';
    const operationId = randomUUID();
    const input = { expectedUserId: memberId, operationId, name: '示例相机', purchasePriceCents: 10_000,
      purchaseDate: NOW - 10 * 86_400_000 };
    expect((await request(owner, 'POST', root, input)).statusCode).toBe(409);
    const created = await request(member, 'POST', root, input);
    expect(created.statusCode).toBe(201);
    const { id, updatedAt } = created.json();
    const path = root + '/' + id + '/cost';
    const cost = { expectedUserId: memberId, expectedUpdatedAt: updatedAt, expectedRefundCents: 0,
      refundCents: 2_000, repairCents: 500, method: 'straightLine', usefulLifeDays: 100, residualCents: 1_000 };
    expect((await request(member, 'PUT', path, { ...cost, expectedUserId: ownerId })).statusCode).toBe(409);
    expect((await request(owner, 'PUT', path, { ...cost, expectedUserId: ownerId })).statusCode).toBe(404);
    expect((await request(member, 'PUT', path, cost)).json()).toMatchObject({ dailyCostCents: 850 });
    const receipt = '/api/v1/financial-planning/operations/' + operationId;
    expect((await request(owner, 'GET', receipt)).statusCode).toBe(404);
    expect((await request(member, 'GET', receipt)).json().response.id).toBe(id);
    expect((await request(owner, 'GET', root + '/summary')).json())
      .toMatchObject({ totalItems: 0, currentDailyCostCents: 0, userId: ownerId });
    expect((await request(member, 'GET', root + '/summary')).json())
      .toMatchObject({ totalItems: 1, currentDailyCostCents: 850, costVersion: 1, userId: memberId });
  });

  it('isolates item details and photo bytes as well as worker status/cancel/results, surviving app restart', async () => {
    const created = await request(owner, 'POST', '/api/v1/items', { name: 'owner-private-camera', purchaseDate: NOW - 86400000 });
    expect(created.statusCode, created.body).toBe(201);
    const id = (created.json() as { id: string }).id;
    const photo = await app.inject({ method: 'PUT', url: `/api/v1/items/${id}/photo`, headers: { ...CSRF, cookie: owner, 'content-type': 'image/webp' }, payload: WEBP });
    expect(photo.statusCode, photo.body).toBe(204);
    expect((await request(owner, 'GET', `/api/v1/items/${id}/photo`)).rawPayload.equals(WEBP)).toBe(true);
    expect((await request(member, 'GET', `/api/v1/items/${id}/photo`)).statusCode).toBe(404);
    expect((await request(member, 'DELETE', `/api/v1/items/${id}/photo`)).statusCode).toBe(404);
    expect((await request(member, 'GET', `/api/v1/items/${id}`)).statusCode).toBe(404);
    expect((await request(member, 'GET', '/api/v1/items')).body).not.toContain('owner-private-camera');
    const job = await app.inject({ method: 'POST', url: '/api/v1/items/cutouts', headers: { ...CSRF, cookie: owner, 'content-type': 'image/webp' }, payload: WEBP });
    expect(job.statusCode, job.body).toBe(202);
    await app.close();
    await startApp();
    const calls = fetchImpl.mock.calls.length;
    for (const [method, suffix] of [['GET', ''], ['DELETE', ''], ['GET', '/candidates/0/preview'], ['GET', '/candidates/0/image']] as const) {
      expect((await request(member, method, `/api/v1/items/cutouts/${JOB}${suffix}`)).statusCode).toBe(404);
    }
    expect(fetchImpl.mock.calls.length).toBe(calls);
    expect((await request(owner, 'GET', `/api/v1/items/cutouts/${JOB}`)).statusCode).toBe(200);
  });

  it('keeps a delayed generation bound to its original user while another user reads and attempts cancellation', async () => {
    const saved = await request(owner, 'PUT', '/api/v1/ai/config', {
      enabled: true, mode: 'chat-completions', name: 'private provider', url: 'https://provider.test/v1/chat/completions',
      method: 'POST', model: 'private-model', timeoutMs: 5000, headers: {}, auth: { kind: 'bearer' },
      bodyTemplate: null, responsePath: 'choices[0].message.content', secret: 'private-secret',
    });
    expect(saved.statusCode, saved.body).toBe(200);
    let release!: () => void;
    const gate = new Promise<void>((resolve) => { release = resolve; });
    const envelope = JSON.stringify({ message: 'owner-only answer', toolCall: null, clarification: null });
    fetchImpl.mockImplementation(async () => {
      await gate;
      const text = `data: ${JSON.stringify({ choices: [{ index: 0, delta: { content: envelope } }] })}\n\n` +
        `data: ${JSON.stringify({ choices: [{ index: 0, delta: {}, finish_reason: 'stop' }] })}\n\ndata: [DONE]\n\n`;
      return new Response(text, { headers: { 'content-type': 'text/event-stream' } });
    });
    try {
      const conversation = (await request(owner, 'POST', '/api/v1/assistant/conversations', { title: 'delayed private turn' })).json() as { id: string };
      const created = await request(owner, 'POST', `/api/v1/assistant/conversations/${conversation.id}/generations`, {
        version: 1, clientRequestId: 'same-client-request', input: { type: 'text', text: 'hello' },
      });
      expect(created.statusCode, created.body).toBe(202);
      const generation = (created.json() as { generation: { id: string } }).generation;
      const route = `/api/v1/assistant/conversations/${conversation.id}/generations/${generation.id}`;
      expect((await request(member, 'GET', '/api/v1/assistant/conversations')).body).not.toContain(conversation.id);
      expect((await request(member, 'POST', `${route}/cancel`)).statusCode).toBe(404);
      expect((await request(member, 'GET', `${route}/events`)).statusCode).toBe(404);
      const pending = (await request(owner, 'GET', route)).json() as { generation: { status: string } };
      expect(['accepted', 'running']).toContain(pending.generation.status);
      release();
      let status = pending.generation.status;
      for (let attempt = 0; attempt < 100 && ['accepted', 'running'].includes(status); attempt += 1) {
        await new Promise((resolve) => setTimeout(resolve, 5));
        status = ((await request(owner, 'GET', route)).json() as { generation: { status: string } }).generation.status;
      }
      expect(status).toBe('completed');
      const events = await request(owner, 'GET', `${route}/events`);
      expect(events.statusCode).toBe(200);
      expect(events.body).toContain('owner-only answer');
      expect((await request(member, 'GET', '/api/v1/assistant/conversations')).body).not.toContain('owner-only answer');
    } finally { release(); }
  });

  it('keeps the inviting admin and registered member separate in CSV exports and SQLite snapshots', async () => {
    const ledgers = [
      { cookie: owner, userId: ownerId, note: 'owner-entry', model: 'owner-model' },
      { cookie: member, userId: memberId, note: 'member-entry', model: 'member-model' },
    ];
    // Both ledgers have the same built-in account and independently use the same operation ID.
    const operationId = randomUUID();
    for (const { cookie, note, model } of ledgers) {
      const configured = await request(cookie, 'PUT', '/api/v1/ai/config', { enabled: false, model });
      expect(configured.statusCode).toBe(200);
      const created = await request(cookie, 'POST', '/api/v1/transactions', {
        operationId, note, type: 0, amountCents: 250, date: NOW - 1000,
        categoryId: 'builtin-expense-food', accountId: 'builtin-default-account', fundPurpose: null,
      });
      expect(created.statusCode).toBe(201);
    }

    for (const { cookie, userId, note, model } of ledgers) {
      const csv = await request(cookie, 'GET', '/api/v1/export/transactions.csv');
      expect(csv.statusCode).toBe(200);
      expect(parseCsvWithHeader(csv.body).records).toMatchObject([{ note }]);
      expect(csv.body).not.toContain(operationId);
      for (const ledger of ledgers) expect(csv.body).not.toContain(ledger.model);

      const backup = await request(cookie, 'POST', '/api/v1/backups');
      expect(backup.statusCode).toBe(201);
      const { fileName } = backup.json() as { fileName: string };
      const file = join(identity.getLedger(userId)!.dataDir, 'backups', fileName);
      const snapshot = new Database(file, { readonly: true, fileMustExist: true });
      try {
        expect(snapshot.prepare('SELECT note FROM transactions').all()).toEqual([{ note }]);
        expect(snapshot.prepare(
          "SELECT operation_id, actor_id, json_extract(response_json, '$.note') AS note FROM financial_operations",
        ).all()).toEqual([{ operation_id: operationId, actor_id: userId, note }]);
        expect(snapshot.prepare(
          "SELECT json_extract(value_json, '$.model') AS model FROM settings WHERE key = ?",
        ).all(AI_PROVIDER_SETTING_KEY)).toEqual([{ model }]);
        expect(snapshot.prepare(
          "SELECT name FROM sqlite_master WHERE name IN ('invitations', 'ledger_bindings')",
        ).all()).toEqual([]);
      } finally {
        snapshot.close();
      }
    }
  });

  it('creates personal backups with no other ledger or central credentials', async () => {
    const backup = await request(member, 'POST', '/api/v1/backups');
    expect(backup.statusCode, backup.body).toBe(201);
    const listed = await request(member, 'GET', '/api/v1/backups');
    expect(listed.statusCode).toBe(200);
    const ownerList = await request(owner, 'GET', '/api/v1/backups');
    expect(ownerList.body).not.toContain((backup.json() as { fileName: string }).fileName);
    const ledger = identity.getLedger(memberId)!;
    const check = openDatabase({ ...config, ...ledger });
    expect(check.prepare('SELECT COUNT(*) AS n FROM users').get()).toEqual({ n: 0 });
    expect(check.prepare("SELECT name FROM sqlite_master WHERE name = 'invitations'").get()).toBeUndefined();
    closeDatabase(check);
  });

  it('bounds contexts, evicts idle graphs safely, and rejects a missing mapped ledger instead of creating one', async () => {
    await app.close();
    app = buildApp({ config, db, identityStore: identity, maxTenantContexts: 1, secureCookies: false });
    await app.ready();
    expect((await request(owner, 'GET', '/api/v1/unknown-does-not-pin-context')).statusCode).toBe(404);
    for (const cookie of [owner, member, owner, member]) {
      const response = await request(cookie, 'GET', '/api/v1/assistant/conversations');
      expect(response.statusCode, response.body).toBe(200);
    }
    await app.close();
    const ledger = identity.getLedger(memberId)!;
    rmSync(ledger.dbFile);
    app = buildApp({ config, db, identityStore: identity, secureCookies: false });
    await app.ready();
    expect((await request(member, 'GET', '/api/v1/accounts')).statusCode).toBe(500);
    expect((await request(owner, 'GET', '/api/v1/accounts')).statusCode).toBe(200);
  });

  it('keeps a disconnected provider handler pinned and refuses late service construction during shutdown', async () => {
    const manager = new TenantContextManager(identity, config, db, 1);
    const ownerRequest = { auth: { userId: ownerId, expiresAtMs: Date.now() + 10000 } } as AuthedRequest;
    const memberRequest = { auth: { userId: memberId, expiresAtMs: Date.now() + 10000 } } as AuthedRequest;
    const responseClosed = await manager.lease(ownerRequest);
    responseClosed(); // Connection lost; provider handler has not returned.
    await expect(manager.lease(memberRequest)).rejects.toMatchObject({ statusCode: 503, code: 'TENANT_BUSY' });
    manager.handlerFinished(ownerRequest);
    const memberClosed = await manager.lease(memberRequest);
    const context = manager.forRequest(memberRequest);
    await manager.drain();
    const lateFactory = vi.fn(() => 'must not run');
    expect(() => context.service(Symbol('late'), lateFactory)).toThrow();
    expect(lateFactory).not.toHaveBeenCalled();
    memberClosed();
    manager.handlerFinished(memberRequest);
    await manager.close();

    // Background work also pins an otherwise idle context until its task settles.
    const graph = new TenantContext(ownerId, db, config.dbFile, dataDir, false);
    let working = true;
    graph.whileBusy(() => working);
    expect(graph.idle).toBe(false);
    working = false;
    expect(graph.idle).toBe(true);
    await graph.close();
  });
});
