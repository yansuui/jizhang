/**
 * Item inventory acceptance tests: isolated records, lifecycle costs, optional
 * transaction links, authenticated photos, and photo backup coverage.
 */
import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { backupDatabase } from '../src/db/migrate.js';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { SESSION_COOKIE } from '../src/plugins/auth.js';
import { AuthService } from '../src/services/auth-service.js';
import { ItemService, type ItemDto, type ItemSummaryDto } from '../src/services/item-service.js';

const USERNAME = 'quiz';
const PASSWORD = 'correct horse battery staple';
const CSRF = { 'x-requested-with': 'fetch' } as const;
const NOW = new Date(2026, 8, 26, 12, 0, 0).getTime();
const PURCHASE_DATE = new Date(2024, 4, 26).getTime();
const PURCHASE_CENTS = 879_900;
const PNG_BYTES = Buffer.from('89504e470d0a1a0a0000000d4948445200000001000000010806000000', 'hex');
// Real 24x24 lossless WebP (48 bytes): transparent background, opaque red center.
// Transparency belongs to this fixture; the server validates the container and
// must store and return the uploaded bytes unchanged (no image conversion).
const TRANSPARENT_WEBP_BYTES = Buffer.from(
  'UklGRigAAABXRUJQVlA4TBsAAAAvF8AFEAYyaRsv9a+zZ9k52l2R/k/Ao6I3URIA',
  'base64',
);

let db: Db;
let app: FastifyInstance;
let cookie: string;
const tempDirs: string[] = [];

function headers() {
  return { ...CSRF, Cookie: SESSION_COOKIE + '=' + cookie };
}

async function login(): Promise<string> {
  const response = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    headers: CSRF,
    payload: { username: USERNAME, password: PASSWORD },
  });
  expect(response.statusCode, response.body).toBe(200);
  const session = (response.cookies as { name: string; value: string }[]).find(
    (entry) => entry.name === SESSION_COOKIE,
  );
  if (session === undefined) throw new Error('login did not set the session cookie');
  return session.value;
}

async function createTransaction(
  type: 0 | 1,
  overrides: Record<string, unknown> = {},
): Promise<string> {
  const response = await app.inject({
    method: 'POST',
    url: '/api/v1/transactions',
    headers: headers(),
    payload: {
      type,
      amountCents: 879_900,
      categoryId: type === 0 ? 'builtin-expense-shopping' : 'builtin-income-other',
      accountId: 'builtin-default-account',
      date: PURCHASE_DATE,
      note: type === 0 ? '相机购入' : '相机售出',
      ...overrides,
    },
  });
  expect(response.statusCode, response.body).toBe(201);
  return (response.json() as { id: string }).id;
}

async function createItem(overrides: Record<string, unknown> = {}): Promise<ItemDto> {
  const response = await app.inject({
    method: 'POST',
    url: '/api/v1/items',
    headers: headers(),
    payload: {
      name: 'Sony α7C II',
      category: '数码 / 摄影器材',
      purchasePriceCents: PURCHASE_CENTS,
      purchaseDate: PURCHASE_DATE,
      ...overrides,
    },
  });
  expect(response.statusCode, response.body).toBe(201);
  return response.json() as ItemDto;
}

async function financialSnapshot(): Promise<unknown[]> {
  const urls = [
    '/api/v1/accounts/balances',
    '/api/v1/stats/category-share?from=' + PURCHASE_DATE + '&to=' + (NOW + 86_400_000),
    '/api/v1/stats/monthly-trend?months=1',
    '/api/v1/budget/overview',
  ];
  const responses = await Promise.all(
    urls.map((url) => app.inject({ method: 'GET', url, headers: headers() })),
  );
  for (const response of responses) expect(response.statusCode, response.body).toBe(200);
  return responses.map((response) => response.json());
}

beforeEach(async () => {
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);

  const config = loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    JIZHANG_USERNAME: USERNAME,
    JIZHANG_PASSWORD_HASH: 'unused',
    DATA_DIR: './data',
  });
  const authService = new AuthService(db, {
    sessionTtlDays: config.sessionTtlDays,
    now: () => NOW,
  });
  await authService.setPassword(USERNAME, PASSWORD);

  app = buildApp({ config, db, authService, secureCookies: false, now: () => NOW });
  await app.ready();
  cookie = await login();
});

afterEach(async () => {
  await app.close();
  closeDatabase(db);
  for (const directory of tempDirs.splice(0)) {
    rmSync(directory, { recursive: true, force: true });
  }
});

describe('item routes and lifecycle', () => {
  it('requires an authenticated session', async () => {
    const response = await app.inject({ method: 'GET', url: '/api/v1/items' });
    expect(response.statusCode).toBe(401);
    expect(response.json()).toEqual({
      error: { code: expect.any(String), message: expect.any(String) },
    });
  });

  it('creates, filters, updates, sells, and computes server-owned costs', async () => {
    const item = await createItem();
    expect(item.status).toBe('active');
    expect(item.heldDays).toBe(853);
    expect(item.dailyCostCents).toBe(Math.round(PURCHASE_CENTS / 853));

    const filtered = await app.inject({
      method: 'GET',
      url: '/api/v1/items?status=active&category=' + encodeURIComponent('数码 / 摄影器材'),
      headers: headers(),
    });
    expect(filtered.statusCode).toBe(200);
    expect((filtered.json() as { total: number }).total).toBe(1);

    const idle = await app.inject({
      method: 'PATCH',
      url: '/api/v1/items/' + item.id,
      headers: headers(),
      payload: { status: 'idle', note: '日常使用' },
    });
    expect(idle.statusCode).toBe(200);
    expect((idle.json() as ItemDto).status).toBe('idle');

    const sold = await app.inject({
      method: 'POST',
      url: '/api/v1/items/' + item.id + '/sell',
      headers: headers(),
      payload: {
        closedDate: NOW,
        salePriceCents: 400_000,
      },
    });
    expect(sold.statusCode, sold.body).toBe(200);
    const soldItem = sold.json() as ItemDto;
    expect(soldItem.status).toBe('sold');
    expect(soldItem.netCostCents).toBe(479_900);
    expect(soldItem.dailyCostCents).toBe(Math.round(479_900 / 853));

    const duplicateSale = await app.inject({
      method: 'POST',
      url: '/api/v1/items/' + item.id + '/sell',
      headers: headers(),
      payload: { closedDate: NOW, salePriceCents: 1 },
    });
    expect(duplicateSale.statusCode).toBe(409);
    expect(duplicateSale.json()).toMatchObject({ error: { code: 'CONFLICT' } });
  });

  it('supports unknown price and same-day items without fabricating a daily cost', async () => {
    const item = await createItem({
      name: '赠送的纪念品',
      purchasePriceCents: null,
      purchaseDate: NOW,
    });
    expect(item.heldDays).toBe(0);
    expect(item.netCostCents).toBeNull();
    expect(item.dailyCostCents).toBeNull();
  });

  it('validates dates, amounts, categories, and transaction link types', async () => {
    const expenseId = await createTransaction(0);
    const linked = await createItem({ purchaseTransactionId: expenseId });
    expect(linked.purchaseTransactionId).toBe(expenseId);

    const incomeId = await createTransaction(1);
    const wrongPurchaseType = await app.inject({
      method: 'POST',
      url: '/api/v1/items',
      headers: headers(),
      payload: {
        name: '错误关联',
        purchaseDate: PURCHASE_DATE,
        purchaseTransactionId: incomeId,
      },
    });
    expect(wrongPurchaseType.statusCode).toBe(400);

    const future = await app.inject({
      method: 'POST',
      url: '/api/v1/items',
      headers: headers(),
      payload: { name: '未来物品', purchaseDate: NOW + 2 * 86_400_000 },
    });
    expect(future.statusCode).toBe(400);

    const negative = await app.inject({
      method: 'POST',
      url: '/api/v1/items',
      headers: headers(),
      payload: { name: '负数', purchaseDate: PURCHASE_DATE, purchasePriceCents: -1 },
    });
    expect(negative.statusCode).toBe(400);

    const futureClose = await app.inject({
      method: 'POST',
      url: '/api/v1/items/' + linked.id + '/retire',
      headers: headers(),
      payload: { closedDate: NOW + 86_400_000 },
    });
    expect(futureClose.statusCode).toBe(400);

    const retired = await app.inject({
      method: 'POST',
      url: '/api/v1/items/' + linked.id + '/retire',
      headers: headers(),
      payload: { closedDate: PURCHASE_DATE + 5 * 86_400_000 },
    });
    expect(retired.statusCode).toBe(200);
    const movedPurchaseDate = await app.inject({
      method: 'PATCH',
      url: '/api/v1/items/' + linked.id,
      headers: headers(),
      payload: { purchaseDate: PURCHASE_DATE + 6 * 86_400_000 },
    });
    expect(movedPurchaseDate.statusCode).toBe(400);
    expect(movedPurchaseDate.json()).toMatchObject({
      error: { message: '购入日期不能晚于售出或退役日期。' },
    });
  });

  it('searches literal SQL wildcard characters as text', async () => {
    await createItem({ name: '相机 100%' });
    await createItem({ name: '相机 1000' });
    const response = await app.inject({
      method: 'GET',
      url: '/api/v1/items?q=%25',
      headers: headers(),
    });
    expect(response.statusCode).toBe(200);
    const result = response.json() as { items: ItemDto[]; total: number };
    expect(result.total).toBe(1);
    expect(result.items[0]?.name).toBe('相机 100%');
  });

  it('links existing bills without creating or mutating ledger rows or financial views', async () => {
    const expenseId = await createTransaction(0);
    const incomeId = await createTransaction(1, { amountCents: 400_000, date: NOW });
    const beforeCount = (
      db.prepare('SELECT COUNT(*) AS count FROM transactions').get() as { count: number }
    ).count;
    const before = await financialSnapshot();

    const item = await createItem({ purchaseTransactionId: expenseId });
    await app.inject({
      method: 'PATCH',
      url: '/api/v1/items/' + item.id,
      headers: headers(),
      payload: { note: '保留原账单，不重复记账' },
    });
    const sold = await app.inject({
      method: 'POST',
      url: '/api/v1/items/' + item.id + '/sell',
      headers: headers(),
      payload: { closedDate: NOW, salePriceCents: 400_000, saleTransactionId: incomeId },
    });
    expect(sold.statusCode).toBe(200);
    expect((sold.json() as ItemDto).saleTransactionId).toBe(incomeId);
    const removed = await app.inject({
      method: 'DELETE',
      url: '/api/v1/items/' + item.id,
      headers: headers(),
    });
    expect(removed.statusCode).toBe(204);

    const afterCount = (
      db.prepare('SELECT COUNT(*) AS count FROM transactions').get() as { count: number }
    ).count;
    expect(afterCount).toBe(beforeCount);
    expect(await financialSnapshot()).toEqual(before);
    expect(db.prepare('SELECT deleted FROM transactions WHERE id = ?').get(expenseId)).toEqual({
      deleted: 0,
    });
  });

  it('keeps an explicit purchase price and link through retirement without ledger writes', async () => {
    const purchaseId = await createTransaction(0, { amountCents: 450_000, note: '物品测试购入' });
    const countRows = (table: 'transactions' | 'asset_items'): number =>
      (db.prepare('SELECT COUNT(*) AS count FROM ' + table).get() as { count: number }).count;
    const beforeTransactions = countRows('transactions');
    const item = await createItem({
      name: '家庭测试键盘',
      category: '数码 / 外设',
      purchasePriceCents: 450_000,
      purchaseTransactionId: purchaseId,
    });

    const retirement = await app.inject({
      method: 'POST',
      url: '/api/v1/items/' + item.id + '/retire',
      headers: headers(),
      payload: { closedDate: NOW },
    });
    expect(retirement.statusCode, retirement.body).toBe(200);
    const retired = retirement.json() as ItemDto;
    expect(retired).toMatchObject({
      status: 'retired',
      purchasePriceCents: 450_000,
      purchaseTransactionId: purchaseId,
      salePriceCents: null,
      saleTransactionId: null,
    });
    expect(retired.netCostCents).toBe(450_000);

    expect(countRows('transactions')).toBe(beforeTransactions);
    expect(countRows('asset_items')).toBe(1);
    expect(db.prepare('SELECT deleted FROM transactions WHERE id = ?').get(purchaseId)).toEqual({
      deleted: 0,
    });
  });

  it('keeps item references when a linked transaction is later deleted', async () => {
    const expenseId = await createTransaction(0);
    const item = await createItem({ purchaseTransactionId: expenseId });
    const removed = await app.inject({
      method: 'DELETE',
      url: '/api/v1/transactions/' + expenseId,
      headers: headers(),
    });
    expect(removed.statusCode).toBe(204);
    const response = await app.inject({
      method: 'GET',
      url: '/api/v1/items/' + item.id,
      headers: headers(),
    });
    expect(response.statusCode).toBe(200);
    expect((response.json() as ItemDto).purchaseTransactionId).toBe(expenseId);
    const edited = await app.inject({
      method: 'PATCH',
      url: '/api/v1/items/' + item.id,
      headers: headers(),
      payload: { note: '原账单已删除，但物品仍可编辑' },
    });
    expect(edited.statusCode).toBe(200);
    expect((edited.json() as ItemDto).purchaseTransactionId).toBe(expenseId);
  });
});

describe('item depreciation and ownership cost', () => {
  const cost = {
    method: 'straightLine',
    usefulLifeDays: 100,
    residualCents: 1_000,
    repairCents: 500,
    refundCents: 2_000,
  };
  const purchase = new Date(2026, 8, 16).getTime();

  function setCost(item: ItemDto, overrides: Record<string, unknown> = {}) {
    return app.inject({
      method: 'PUT',
      url: '/api/v1/items/' + item.id + '/cost',
      headers: headers(),
      payload: { expectedUpdatedAt: item.updatedAt, ...cost, ...overrides },
    });
  }

  it('preserves old items, persists cost changes and rejects stale or duplicate edits', async () => {
    const before = await financialSnapshot();
    const item = await createItem({ purchasePriceCents: 10_000, purchaseDate: purchase });
    expect(item.cost).toEqual({
      method: 'none',
      usefulLifeDays: null,
      residualCents: 0,
      repairCents: 0,
      refundCents: 0,
      refundSource: 'manual',
      estimatedValueCents: 10_000,
      depreciatedCents: 0,
    });
    const saved = await setCost(item);
    expect(saved.statusCode, saved.body).toBe(200);
    const updated = saved.json() as ItemDto;
    expect(updated.updatedAt).toBeGreaterThan(item.updatedAt);
    expect(updated).toMatchObject({
      heldDays: 10,
      netCostCents: 8_500,
      dailyCostCents: 850,
      cost: { ...cost, refundSource: 'manual', estimatedValueCents: 7_300, depreciatedCents: 700 },
    });
    expect((await setCost(item)).statusCode).toBe(409);
    const idle = await app.inject({
      method: 'PATCH',
      url: '/api/v1/items/' + item.id,
      headers: headers(),
      payload: { status: 'idle' },
    });
    expect(idle.json()).toMatchObject({ status: 'idle', cost: updated.cost, dailyCostCents: 850 });
    expect((await setCost(updated, { repairCents: 700 })).statusCode).toBe(409);
    const summary = await app.inject({
      method: 'GET',
      url: '/api/v1/items/summary',
      headers: headers(),
    });
    expect(summary.json()).toMatchObject({
      cumulativePurchaseCents: 10_000,
      currentDailyCostCents: 850,
    });

    const sell = (expectedUpdatedAt: number) =>
      app.inject({
        method: 'POST',
        url: '/api/v1/items/' + item.id + '/sell',
        headers: headers(),
        payload: {
          expectedUpdatedAt,
          closedDate: new Date(2026, 8, 21).getTime(),
          salePriceCents: 6_000,
        },
      });
    expect((await sell(updated.updatedAt)).statusCode).toBe(409);
    const sold = await sell((idle.json() as ItemDto).updatedAt);
    expect(sold.json()).toMatchObject({
      status: 'sold',
      heldDays: 5,
      netCostCents: 2_500,
      dailyCostCents: 500,
      cost: { ...cost, estimatedValueCents: 7_650, depreciatedCents: 350 },
    });
    const afterSale = new ItemService(db, { now: () => NOW + 100 * 86_400_000 });
    expect(afterSale.getById(item.id)).toEqual(sold.json());
    expect(afterSale.summary().currentDailyCostCents).toBe(0);
    expect(await financialSnapshot()).toEqual(before);
    expect(db.prepare('SELECT COUNT(*) AS n FROM transactions').get()).toEqual({ n: 0 });
  });

  it('accepts explicit same-day settings and restores them only in this ledger', async () => {
    const item = await createItem({ purchasePriceCents: 10_000, purchaseDate: NOW, cost });
    expect(item).toMatchObject({
      heldDays: 0,
      dailyCostCents: null,
      netCostCents: 8_500,
      cost: { ...cost, estimatedValueCents: 8_000, depreciatedCents: 0 },
    });
    const directory = mkdtempSync(path.join(tmpdir(), 'jizhang-item-cost-'));
    tempDirs.push(directory);
    const backupPath = backupDatabase(db, directory);
    if (backupPath === null) throw new Error('database backup was not created');
    const restored = new Database(backupPath);
    const separate = new Database(':memory:');
    try {
      initializeDatabase(restored, null);
      initializeDatabase(restored, null);
      initializeDatabase(separate, null);
      expect(new ItemService(restored, { now: () => NOW }).getById(item.id)).toEqual(item);
      const otherService = new ItemService(separate, { now: () => NOW });
      expect(otherService.getById(item.id)).toBeUndefined();
      separate
        .prepare(
          'INSERT INTO asset_items (id, name, purchase_date, created_at, updated_at) VALUES (?, ?, ?, ?, ?)',
        )
        .run(item.id, 'other', NOW, NOW, NOW);
      expect(otherService.getById(item.id)?.cost).toMatchObject({ repairCents: 0, refundCents: 0 });
    } finally {
      restored.close();
      separate.close();
    }
  });

  it('reads attributable refunds once and never treats a receipt shared across items as fully attributable', async () => {
    const expense = await createTransaction(0, { amountCents: 10_000 });
    const linked = {
      purchasePriceCents: 10_000,
      purchaseDate: purchase,
      purchaseTransactionId: expense,
    };
    const item = await createItem({ ...linked, cost: { ...cost, refundCents: null } });
    expect(item.cost).toMatchObject({ refundSource: 'linked', refundCents: 0 });
    expect((await setCost(item)).statusCode).toBe(400);
    const refund = await createTransaction(1, {
      amountCents: 2_000,
      categoryId: 'builtin-income-refund',
      isRefund: true,
      refundLinkedTxIds: [expense],
      date: NOW,
    });
    const before = await financialSnapshot();
    const service = new ItemService(db, { now: () => NOW });
    expect(service.getById(item.id)).toMatchObject({
      netCostCents: 8_500,
      dailyCostCents: 850,
      cost: { ...cost, refundSource: 'linked', estimatedValueCents: 7_300 },
    });
    expect(service.summary().currentDailyCostCents).toBe(850);
    const another = await createItem(linked);
    for (const row of service.list({ limit: 1 }).items) {
      expect(row).toMatchObject({
        dailyCostCents: null,
        netCostCents: null,
        cost: { refundSource: 'unavailable', refundCents: null, estimatedValueCents: null },
      });
    }
    expect(service.summary().currentDailyCostCents).toBe(0);
    service.remove(another.id);
    expect(service.getById(item.id)?.cost.refundCents).toBe(2_000);
    expect(await financialSnapshot()).toEqual(before);
    const removed = await app.inject({
      method: 'DELETE',
      url: '/api/v1/transactions/' + refund,
      headers: headers(),
    });
    expect(removed.statusCode, removed.body).toBe(204);
    expect(service.getById(item.id)?.cost.refundCents).toBe(0);
    const second = await createTransaction(0, { amountCents: 10_000 });
    await createTransaction(1, {
      amountCents: 1_000,
      categoryId: 'builtin-income-refund',
      isRefund: true,
      refundLinkedTxIds: [expense, second],
      date: NOW,
    });
    expect(service.getById(item.id)).toMatchObject({
      netCostCents: null,
      cost: { refundSource: 'unavailable', refundCents: null, estimatedValueCents: null },
    });
  });

  it('distinguishes unpriced, same-day and zero-cost items in the daily total', async () => {
    const service = new ItemService(db, { now: () => NOW });
    await createItem({ purchasePriceCents: null });
    await createItem({ purchaseDate: NOW });
    expect(service.summary()).toMatchObject({ dailyCostItems: 0, currentDailyCostCents: 0 });
    await createItem({ purchasePriceCents: 0, status: 'idle' });
    expect(service.summary()).toMatchObject({ dailyCostItems: 1, currentDailyCostCents: 0 });
  });

  it('checks the refund shown at confirmation even if the item itself did not change', async () => {
    const original = await createTransaction(0, { amountCents: 10_000 });
    const other = await createTransaction(0, { amountCents: 5_000 });
    const item = await createItem({
      purchaseTransactionId: original,
      purchasePriceCents: 10_000,
      purchaseDate: purchase,
    });
    const refund = await createTransaction(1, {
      amountCents: 3_000,
      date: NOW,
      isRefund: true,
      categoryId: 'builtin-income-refund',
      refundLinkedTxIds: [original, other],
    });
    const url = '/api/v1/financial-planning/refunds/' + refund;
    const { refund: review } = (
      await app.inject({ method: 'GET', url, headers: headers() })
    ).json();
    const originals = review.originals.map(
      (row: { transactionId: string; transactionToken: string }) => ({
        transactionId: row.transactionId,
        expectedTransactionToken: row.transactionToken,
      }),
    );
    const splits = [
      { originalTransactionId: original, amountCents: 1_800 },
      { originalTransactionId: other, amountCents: 1_200 },
    ];
    const split = await app.inject({
      method: 'PUT',
      url: url + '/splits',
      headers: headers(),
      payload: {
        operationId: randomUUID(),
        expectedRevision: review.revision,
        expectedRefundToken: review.refundToken,
        originals,
        splits,
      },
    });
    expect(split.statusCode, split.body).toBe(200);
    const before = await financialSnapshot();
    const service = new ItemService(db, { now: () => NOW });
    expect(service.getById(item.id)).toMatchObject({
      updatedAt: item.updatedAt,
      netCostCents: 8_200,
      cost: { refundCents: 1_800, refundSource: 'linked' },
    });
    for (const value of [0, null]) {
      expect(
        (await setCost(item, { refundCents: null, expectedRefundCents: value })).statusCode,
      ).toBe(409);
    }
    const sale = await app.inject({
      method: 'POST',
      url: '/api/v1/items/' + item.id + '/sell',
      headers: headers(),
      payload: {
        expectedUpdatedAt: item.updatedAt,
        expectedRefundCents: 0,
        closedDate: NOW,
        salePriceCents: 5_000,
      },
    });
    expect(sale.statusCode).toBe(409);
    expect(
      (await setCost(item, { refundCents: null, expectedRefundCents: 1_800 })).json(),
    ).toMatchObject({
      netCostCents: 8_700,
      dailyCostCents: 870,
      cost: { estimatedValueCents: 7_480 },
    });
    expect(await financialSnapshot()).toEqual(before);
  });

  it('allows corrections of unlinked prices atomically with costs, never edits linked bills', async () => {
    const before = await financialSnapshot();
    const item = await createItem({ purchasePriceCents: null, purchaseDate: purchase });
    const service = new ItemService(db, { now: () => NOW });
    expect(
      (await setCost(item, { purchasePriceCents: 10_000, salePriceCents: 0 })).statusCode,
    ).toBe(400);
    expect(service.getById(item.id)).toEqual(item);
    const priced = (await setCost(item, { purchasePriceCents: 10_000 })).json() as ItemDto;
    expect(priced).toMatchObject({ purchasePriceCents: 10_000, netCostCents: 8_500 });
    const sold = service.sell(item.id, { closedDate: NOW });
    expect(sold.netCostCents).toBeNull();
    expect((await setCost(sold, { salePriceCents: 9_500 })).json()).toMatchObject({
      salePriceCents: 9_500,
      netCostCents: -1_000,
      dailyCostCents: -100,
      cost: { estimatedValueCents: 7_300 },
    });
    expect(await financialSnapshot()).toEqual(before);
    const bill = await createTransaction(0);
    const income = await createTransaction(1);
    const linked = await createItem({ purchaseTransactionId: bill });
    const closed = service.sell(linked.id, { closedDate: NOW, saleTransactionId: income });
    for (const extra of [{ salePriceCents: 0 }, { purchasePriceCents: 0 }, { dailyCostCents: 0 }]) {
      expect((await setCost(closed, { refundCents: null, ...extra })).statusCode).toBe(400);
    }
    expect(service.getById(linked.id)).toEqual(closed);
  });

  it('guards a selected original before creating and replays the same item after the original changes', async () => {
    const expense = await createTransaction(0, { amountCents: 10_000 });
    const url = '/api/v1/transactions/' + expense;
    const original = (await app.inject({ method: 'GET', url, headers: headers() })).json();
    const payload = {
      operationId: randomUUID(),
      name: '相机',
      purchasePriceCents: 10_000,
      purchaseTransactionId: expense,
      expectedPurchaseUpdatedAt: original.updatedAt,
      purchaseDate: original.date,
      cost: { ...cost, refundCents: null },
    };
    const post = (extra = {}) =>
      app.inject({
        method: 'POST',
        url: '/api/v1/items',
        headers: headers(),
        payload: { ...payload, ...extra },
      });
    expect((await post({ expectedPurchaseUpdatedAt: original.updatedAt - 1 })).statusCode).toBe(
      409,
    );
    expect((await post({ purchasePriceCents: 999 })).statusCode).toBe(409);
    expect((await post({ expectedPurchaseRefundCents: 1 })).statusCode).toBe(409);
    const accepted = await post();
    expect(accepted.statusCode, accepted.body).toBe(201);
    expect((await app.inject({ method: 'DELETE', url, headers: headers() })).statusCode).toBe(204);
    expect((await post()).json()).toEqual(accepted.json());
    expect((await post({ name: '改名' })).statusCode).toBe(409);
    expect(new ItemService(db).list().total).toBe(1);
  });

  it('rejects a changed purchase refund before linking without leaving a receipt or a second copy', async () => {
    const purchaseTransactionId = await createTransaction(0, { amountCents: 10_000 });
    const operationId = randomUUID();
    const source = (
      await app.inject({
        method: 'GET',
        url: '/api/v1/transactions/' + purchaseTransactionId,
        headers: headers(),
      })
    ).json();
    await createTransaction(1, {
      amountCents: 2_000,
      date: NOW,
      categoryId: 'builtin-income-refund',
      isRefund: true,
      refundLinkedTxIds: [purchaseTransactionId],
    });
    const post = (expectedPurchaseRefundCents: number) =>
      app.inject({
        method: 'POST',
        url: '/api/v1/items',
        headers: headers(),
        payload: {
          operationId,
          purchaseTransactionId,
          name: '相机',
          expectedPurchaseUpdatedAt: source.updatedAt,
          expectedPurchaseRefundCents,
          purchasePriceCents: source.amountCents,
          purchaseDate: source.date,
          cost: { ...cost, refundCents: null },
        },
      });
    expect((await post(0)).statusCode).toBe(409);
    expect(
      db
        .prepare('SELECT COUNT(*) n FROM financial_operations WHERE operation_id = ?')
        .get(operationId),
    ).toEqual({ n: 0 });
    const accepted = await post(2_000);
    expect(accepted.statusCode).toBe(201);
    expect(accepted.json()).toMatchObject({ netCostCents: 8_500, cost: { refundCents: 2_000 } });
    expect(new ItemService(db).list().total).toBe(1);
  });

  it('stops straight-line depreciation on retirement and excludes future refunds until receipt', async () => {
    const expense = await createTransaction(0, { amountCents: 10_000 });
    const item = await createItem({
      purchaseDate: purchase,
      purchasePriceCents: 10_000,
      purchaseTransactionId: expense,
      cost: { ...cost, refundCents: null },
    });
    await createTransaction(1, {
      amountCents: 9_800,
      date: NOW + 1,
      categoryId: 'builtin-income-refund',
      isRefund: true,
      refundLinkedTxIds: [expense],
    });
    const service = new ItemService(db, { now: () => NOW });
    expect(service.getById(item.id)?.cost.refundCents).toBe(0);
    expect(
      service.retire(item.id, {
        closedDate: NOW,
        expectedUpdatedAt: item.updatedAt,
        expectedRefundCents: 0,
      }),
    ).toMatchObject({
      heldDays: 10,
      dailyCostCents: 1_050,
      cost: { estimatedValueCents: 9_100, depreciatedCents: 900 },
    });
    const later = new ItemService(db, { now: () => NOW + 100 * 86_400_000 });
    expect(later.getById(item.id)).toMatchObject({
      heldDays: 10,
      dailyCostCents: 70,
      cost: { refundCents: 9_800, estimatedValueCents: 200, depreciatedCents: 0 },
    });
    expect(later.summary()).toMatchObject({ currentDailyCostCents: 0, dailyCostItems: 0 });
  });

  it('validates the whole configuration and rolls back rejected inserts and edits', async () => {
    const item = await createItem({ purchasePriceCents: 10_000, purchaseDate: purchase, cost });
    for (const invalid of [
      { expectedUpdatedAt: null },
      { method: 'unknown' },
      { usefulLifeDays: 0 },
      { usefulLifeDays: 36_501 },
      { residualCents: 8_001 },
      { repairCents: 0.1 },
      { refundCents: 10_001 },
      { repairCents: Number.MAX_SAFE_INTEGER },
      { refundCents: -1 },
      { repairCents: null },
      { usefulLifeDays: 1.5 },
      { method: 'none' },
    ]) {
      const result = await setCost(item, invalid);
      expect(result.statusCode, result.body).toBe(400);
    }
    const failed = await app.inject({
      method: 'POST',
      url: '/api/v1/items',
      headers: headers(),
      payload: { name: 'bad', purchaseDate: purchase, purchasePriceCents: 1_000, cost },
    });
    expect(failed.statusCode, failed.body).toBe(400);
    const edit = await app.inject({
      method: 'PATCH',
      url: '/api/v1/items/' + item.id,
      headers: headers(),
      payload: { purchasePriceCents: 100 },
    });
    expect(edit.statusCode, edit.body).toBe(400);
    expect(new ItemService(db, { now: () => NOW }).list().items).toEqual([item]);
    const noAuth = await app.inject({
      method: 'PUT',
      url: '/api/v1/items/' + item.id + '/cost',
      headers: CSRF,
      payload: { ...cost, expectedUpdatedAt: item.updatedAt },
    });
    expect(noAuth.statusCode).toBe(401);
  });
});

describe('item photo persistence', () => {
  it('returns a JSON 404 when the item has no stored photo', async () => {
    const item = await createItem({ name: '没有照片的物品' });
    const response = await app.inject({
      method: 'GET',
      url: '/api/v1/items/' + item.id + '/photo',
      headers: headers(),
    });
    expect(response.statusCode).toBe(404);
    expect(response.headers['content-type']).toContain('application/json');
    expect(response.json()).toEqual({
      error: { code: 'NOT_FOUND', message: '物品图片不存在。' },
    });
  });

  it('requires authentication and validates MIME, signature, and size', async () => {
    const item = await createItem();
    const anonymous = await app.inject({
      method: 'PUT',
      url: '/api/v1/items/' + item.id + '/photo',
      headers: { 'content-type': 'image/png', ...CSRF },
      payload: PNG_BYTES,
    });
    expect(anonymous.statusCode).toBe(401);

    const mismatch = await app.inject({
      method: 'PUT',
      url: '/api/v1/items/' + item.id + '/photo',
      headers: { ...headers(), 'content-type': 'image/png' },
      payload: Buffer.from('not an image'),
    });
    expect(mismatch.statusCode).toBe(400);

    const tooManyPixels = Buffer.from(PNG_BYTES);
    tooManyPixels.writeUInt32BE(100_000, 16);
    tooManyPixels.writeUInt32BE(1_000, 20);
    const dimensions = await app.inject({
      method: 'PUT',
      url: '/api/v1/items/' + item.id + '/photo',
      headers: { ...headers(), 'content-type': 'image/png' },
      payload: tooManyPixels,
    });
    expect(dimensions.statusCode).toBe(400);
    expect(dimensions.json()).toMatchObject({
      error: { message: expect.stringContaining('4000 万像素') },
    });

    const oversized = await app.inject({
      method: 'PUT',
      url: '/api/v1/items/' + item.id + '/photo',
      headers: { ...headers(), 'content-type': 'image/png' },
      payload: Buffer.concat([PNG_BYTES, Buffer.alloc(2 * 1024 * 1024)]),
    });
    expect(oversized.statusCode).toBe(413);
    expect(oversized.json()).toMatchObject({ error: { code: 'ITEM_PHOTO_TOO_LARGE' } });
  });

  it('serves only the authenticated stored image and keeps it inside the database backup', async () => {
    const item = await createItem();
    const upload = await app.inject({
      method: 'PUT',
      url: '/api/v1/items/' + item.id + '/photo',
      headers: { ...headers(), 'content-type': 'image/png' },
      payload: PNG_BYTES,
    });
    expect(upload.statusCode).toBe(204);

    const photo = await app.inject({
      method: 'GET',
      url: '/api/v1/items/' + item.id + '/photo',
      headers: headers(),
    });
    expect(photo.statusCode).toBe(200);
    expect(photo.headers['content-type']).toBe('image/png');
    expect(photo.headers['cache-control']).toBe('no-store');
    expect(photo.headers['x-content-type-options']).toBe('nosniff');
    expect(Buffer.from(photo.rawPayload)).toEqual(PNG_BYTES);

    const directory = mkdtempSync(path.join(tmpdir(), 'jizhang-item-photo-'));
    tempDirs.push(directory);
    const backupPath = backupDatabase(db, directory);
    expect(backupPath).not.toBeNull();
    if (backupPath === null) throw new Error('database backup was not created');
    const backup = new Database(backupPath, { readonly: true });
    try {
      const row = backup
        .prepare('SELECT mime_type, image_bytes FROM asset_item_photos WHERE item_id = ?')
        .get(item.id) as { mime_type: string; image_bytes: Buffer } | undefined;
      expect(row?.mime_type).toBe('image/png');
      expect(Buffer.from(row?.image_bytes ?? [])).toEqual(PNG_BYTES);
    } finally {
      backup.close();
    }

    const webpItem = await createItem({ name: 'WebP 照片' });
    const webpUpload = await app.inject({
      method: 'PUT',
      url: '/api/v1/items/' + webpItem.id + '/photo',
      headers: { ...headers(), 'content-type': 'image/webp' },
      payload: TRANSPARENT_WEBP_BYTES,
    });
    expect(webpUpload.statusCode).toBe(204);
    const webp = await app.inject({
      method: 'GET',
      url: '/api/v1/items/' + webpItem.id + '/photo',
      headers: headers(),
    });
    expect(webp.statusCode).toBe(200);
    expect(webp.headers['content-type']).toBe('image/webp');
    expect(Buffer.from(webp.rawPayload)).toEqual(TRANSPARENT_WEBP_BYTES);
  });
});

describe('item summaries and deletion', () => {
  it('counts statuses and keeps soft-deleted items out of summaries', async () => {
    const active = await createItem();
    const idle = await createItem({ name: '耳机', status: 'idle' });
    const retired = await createItem({ name: '旧键盘' });
    const retirement = await app.inject({
      method: 'POST',
      url: '/api/v1/items/' + retired.id + '/retire',
      headers: headers(),
      payload: { closedDate: NOW },
    });
    expect(retirement.statusCode).toBe(200);

    const firstSummary = await app.inject({
      method: 'GET',
      url: '/api/v1/items/summary',
      headers: headers(),
    });
    const summary = firstSummary.json() as ItemSummaryDto;
    expect(summary).toMatchObject({
      totalItems: 3,
      activeItems: 1,
      idleItems: 1,
      soldItems: 0,
      retiredItems: 1,
      cumulativePurchaseCents: PURCHASE_CENTS * 3,
    });
    expect(summary.currentDailyCostCents).toBe(
      Math.round(PURCHASE_CENTS / 853) + Math.round(PURCHASE_CENTS / 853),
    );

    await app.inject({
      method: 'DELETE',
      url: '/api/v1/items/' + active.id,
      headers: headers(),
    });
    const after = await app.inject({
      method: 'GET',
      url: '/api/v1/items/summary',
      headers: headers(),
    });
    expect((after.json() as ItemSummaryDto).totalItems).toBe(2);
    expect((after.json() as ItemSummaryDto).activeItems).toBe(0);
    const hidden = await app.inject({
      method: 'GET',
      url: '/api/v1/items/' + active.id,
      headers: headers(),
    });
    expect(hidden.statusCode).toBe(404);
    expect(
      (await app.inject({ method: 'GET', url: '/api/v1/items/' + idle.id, headers: headers() }))
        .statusCode,
    ).toBe(200);
  });
});
