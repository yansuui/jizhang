import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { dayStart } from '@jizhang/shared';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { SESSION_COOKIE } from '../src/plugins/auth.js';
import { AuthService } from '../src/services/auth-service.js';
import type { AiBillOcrParseResult } from '../src/services/ai-types.js';

const USERNAME = 'quiz';
const PASSWORD = 'correct horse battery staple';
const CSRF = { 'x-requested-with': 'fetch' } as const;
const NOW = dayStart(2026, 11, 22) + 12 * 3_600_000;
const ENCRYPTION_KEY = 'ab'.repeat(32);
const PROVIDER_SECRET_FIXTURE = 'ocr-fixture';

let db: Db;
let app: FastifyInstance;
let cookie: string;
let fetchCalls: Array<{ url: string; body: unknown }> = [];
let fetchResponder: (callIndex: number, body: unknown) => Response | Promise<Response>;

function authed() {
  return { ...CSRF, Cookie: `${SESSION_COOKIE}=${cookie}` };
}

function chatJson(payload: unknown): Response {
  return new Response(
    JSON.stringify({ choices: [{ message: { content: JSON.stringify(payload) } }] }),
    { status: 200, headers: { 'content-type': 'application/json' } },
  );
}

async function configureProvider(mode: 'chat-completions' | 'responses' | 'anthropic' = 'chat-completions') {
  const urlMap = {
    'chat-completions': 'https://api.example.com/v1/chat/completions',
    responses: 'https://api.example.com/v1/responses',
    anthropic: 'https://api.example.com/v1/messages',
  } as const;
  const put = await app.inject({
    method: 'PUT',
    url: '/api/v1/ai/config',
    headers: authed(),
    payload: {
      enabled: true,
      mode,
      url: urlMap[mode],
      model: 'test-text-model',
      timeoutMs: 15_000,
      secret: PROVIDER_SECRET_FIXTURE,
    },
  });
  expect(put.statusCode).toBe(200);
  expect(put.body).not.toContain(PROVIDER_SECRET_FIXTURE);
}

beforeEach(async () => {
  fetchCalls = [];
  fetchResponder = () => chatJson({ items: [] });
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);

  const config = loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    JIZHANG_USERNAME: USERNAME,
    JIZHANG_PASSWORD_HASH: 'unused',
    JIZHANG_AI_ENCRYPTION_KEY: ENCRYPTION_KEY,
    DATA_DIR: './data',
  });
  const auth = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now: () => NOW });
  await auth.setPassword(USERNAME, PASSWORD);

  app = buildApp({
    db,
    config,
    now: () => NOW,
    fetchImpl: async (input, init) => {
      const idx = fetchCalls.length;
      const body = typeof init?.body === 'string' ? JSON.parse(init.body) : null;
      fetchCalls.push({ url: String(input), body });
      return fetchResponder(idx, body);
    },
  });
  const login = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    headers: CSRF,
    payload: { username: USERNAME, password: PASSWORD },
  });
  expect(login.statusCode).toBe(200);
  const setCookie = login.headers['set-cookie'];
  const header = Array.isArray(setCookie) ? setCookie[0] : setCookie;
  cookie = new RegExp(`${SESSION_COOKIE}=([^;]+)`).exec(header ?? '')?.[1] ?? '';
});

afterEach(async () => {
  if (app !== undefined) await app.close();
  if (db !== undefined) closeDatabase(db);
});

describe('POST /api/v1/ai/bill-ocr/parse', () => {
  async function parseScreens(...texts: string[]) {
    const response = await app.inject({
      method: 'POST', url: '/api/v1/ai/bill-ocr/parse', headers: authed(),
      payload: {
        timeZone: 'Asia/Shanghai',
        images: texts.map((ocrText, index) => ({ index, ocrText, sourceHint: 'auto' })),
      },
    });
    expect(response.statusCode).toBe(200);
    return response.json<AiBillOcrParseResult>();
  }

  it('recovers every WeChat list row when the model returns no items, without merging identical payments', async () => {
    await configureProvider();
    const list = [
      '09:41', '账单', '全部账单 | 统计', '2026年12月', '支出 ¥1,238.50 | 收入 ¥20.00',
      '示例餐厅 | − １２.５０', '12月20日 09：15',
      '示例餐厅', '-￥12.50', '12月20日 09:16',
      '示例书店 | -1,213.50', '12-19 16:05:07',
      '稿费 | ＋20.00', '昨天 08:11',
      '零钱提现 | -100.00', '12月18日 14:20',
      '信用卡还款 | -200.00', '12月18日 14:19',
      '转账给朋友 | -36.00', '12月18日 14:18',
    ].join('\n');
    const { imageResults, items } = await parseScreens(list, '示例餐厅 | -12.50\n12月20日 09:16');
    expect(imageResults.map((r) => r.extractedCount)).toEqual([4, 1]);
    expect(items.map((i) => [i.note, i.amountCents, i.type, i.date])).toEqual([
      ['示例餐厅', 1250, 0, Date.parse('2026-12-20T09:15:00+08:00')],
      ['示例餐厅', 1250, 0, Date.parse('2026-12-20T09:16:00+08:00')],
      ['示例书店', 121350, 0, Date.parse('2026-12-19T16:05:07+08:00')],
      ['稿费', 2000, 1, Date.parse('2026-12-21T08:11:00+08:00')],
      ['示例餐厅', 1250, 0, Date.parse('2026-12-20T09:16:00+08:00')],
    ]);
    expect(items[1]?.duplicateInBatch).toBeNull();
    expect(items[4]?.duplicateInBatch?.matchedImageIndex).toBe(0);
    expect(items.every((i) => !i.defaultSelected && i.missing.includes('account'))).toBe(true);
    expect(db.prepare('SELECT count(*) AS n FROM transactions').get()).toEqual({ n: 0 });
  });

  it('keeps a matched category and restores omitted rows without importing the model’s monthly total or guessing an account', async () => {
    await configureProvider();
    fetchResponder = () => chatJson({ items: [
      { type: 'expense', amountYuan: '42.00', note: '示例公交', categoryId: 'builtin-expense-transport',
        accountId: 'builtin-default-account', date: '2026-12-22' },
      { type: 'expense', amountYuan: '52.00', note: '本月支出' },
    ] });
    const { items } = await parseScreens(
      '微信支付账单\n2025年12月 | 支出52.00\n示例面馆 -10.00\n12月31日 19:00\n示例公交 | -42.00\n12月29日 09:05',
    );
    expect(items).toHaveLength(2);
    expect(items[0]).toMatchObject({ note: '示例面馆', amountCents: 1000, date: Date.parse('2025-12-31T19:00:00+08:00') });
    expect(items[1]).toMatchObject({ note: '示例公交', amountCents: 4200, accountId: null,
      categoryId: 'builtin-expense-transport', date: Date.parse('2025-12-29T09:05:00+08:00') });
  });

  it('splits WeChat payment messages into independent vouchers and never borrows another card’s time', async () => {
    await configureProvider();
    const { items } = await parseScreens([
      '10:10', '微信支付', '微信支付凭证', '￥ 8.90', '收款方 | 示例早餐店',
      '支付时间 | 2026年12月20日 08:12:30', '支付方式 | 零钱', '查看账单详情',
      '微信支付凭证', '支付金额', '¥ 26.00', '商户名称', '示例超市',
      '支付时间 | 09:15', '支付方式 | 储蓄卡', '查看详情',
    ].join('\n'));
    expect(items).toHaveLength(2);
    expect(items[0]).toMatchObject({ type: 0, amountCents: 890, note: '示例早餐店',
      date: Date.parse('2026-12-20T08:12:30+08:00'), accountId: null });
    expect(items[1]).toMatchObject({ type: 0, amountCents: 2600, note: '示例超市', date: null,
      missing: expect.arrayContaining(['account', 'date']) });
  });

  it('extracts a single success screen, voucher or list row without requiring a detail view', async () => {
    await configureProvider();
    const { items } = await parseScreens(
      '14:08\n微信支付\n支付成功\n示例咖啡店\n￥19.90\n优惠 ¥3.00\n零钱余额 ¥210.00\n完成',
      '微信支付\n付款凭证\n商户 | 示例书店\n订单金额 15.00元\n实付金额 | 12.50元\n付款时间 | 昨天 13:45',
      '账单\n全部账单\n示例商店 | -5.02\n今天 07:01',
      '微信支付\n示例茶馆\n¥ 9.80\n完成',
    );
    expect(items).toHaveLength(4);
    expect(items[0]).toMatchObject({ note: '示例咖啡店', amountCents: 1990, type: 0, date: null });
    expect(items[1]).toMatchObject({ note: '示例书店', amountCents: 1250, date: Date.parse('2026-12-21T13:45:00+08:00') });
    expect(items[2]).toMatchObject({ note: '示例商店', amountCents: 502, date: Date.parse('2026-12-22T07:01:00+08:00') });
    expect(items[3]).toMatchObject({ note: '示例茶馆', amountCents: 980, date: null });
    expect(items.every((i) => !i.defaultSelected)).toBe(true);
  });

  it('does not manufacture payments from summaries, discounts, failed transactions or ambiguous amounts', async () => {
    await configureProvider();
    const result = await parseScreens(
      '账单\n2026年12月\n总支出 | -1,298.00\n总收入 | +2300.00\n账户余额 | 250.00',
      '微信支付\n支付成功\n已优惠 ¥5.00\n零钱余额 ¥230.00\n完成',
      '微信支付\n付款失败\n示例书店\n¥45.00\n完成',
      '微信支付\n支付凭证\n退款成功\n退款金额 ¥5.00',
      '微信支付\n支付凭证\n转账给朋友\n¥12.00',
      '微信支付\n支付成功\n¥10.00\n¥9.00\n完成',
      '微信支付\n待支付\n应付金额 ￥55.00\n确认支付',
    );
    expect(result.items).toEqual([]);
  });

  it('rejects model entries derived only from the WeChat monthly summary and internal money movements', async () => {
    await configureProvider();
    fetchResponder = () => chatJson({ items: [
      { type: 'expense', amountYuan: '100.00', note: '本月支出' },
      { type: 'expense', amountYuan: '50.00', note: '转账给朋友' },
    ] });
    const result = await parseScreens('账单\n本月支出 | ¥100.00\n转账给朋友 | -50.00\n昨天 12:20');
    expect(result.items).toEqual([]);
  });

  it('does not guess direction after a lost sign and keeps the date and merchant aligned across split columns', async () => {
    await configureProvider();
    const { items } = await parseScreens([
      '账单', '全部账单 | 统计', '示例商铺 | 18.90', '12月20日 08:00',
      '示例车站', '12月19日 09:15 | -2.30',
      '退款-示例商铺 | +18.90', '12月18日 19:15',
      '示例超市 | -9.80', '2026年2月30日 10:30',
    ].join('\n'));
    expect(items).toHaveLength(4);
    expect(items[0]).toMatchObject({ type: null, note: '示例商铺', amountCents: 1890,
      missing: expect.arrayContaining(['type']), defaultSelected: false });
    expect(items[1]).toMatchObject({ type: 0, note: '示例车站', amountCents: 230,
      date: Date.parse('2026-12-19T09:15:00+08:00') });
    expect(items[2]).toMatchObject({ type: 1, isRefundCandidate: true, defaultSelected: false });
    expect(items[3]).toMatchObject({ date: null, defaultSelected: false });
  });

  it('keeps payment and collection vouchers separate, including a split date and a missing year at New Year', async () => {
    await configureProvider();
    const { items } = await parseScreens(
      '微信支付\n商户消费\n¥2.80\n收款方 | 示例商店\n支付时间 | 2026年12月19日\n12:09:30\n查看详情\n微信收款凭证\n￥10.50\n付款方 | 示例商户\n收款时间 12月31日 18:05',
      '微信支付\n支付成功 | ¥ 12.50\n示例商户\n完成',
    );
    expect(items).toHaveLength(3);
    expect(items[0]).toMatchObject({ note: '示例商店', date: Date.parse('2026-12-19T12:09:30+08:00') });
    expect(items[1]).toMatchObject({ note: '示例商户', amountCents: 1050, type: 1,
      date: Date.parse('2025-12-31T18:05:00+08:00'), defaultSelected: false });
    expect(items[2]).toMatchObject({ type: 0, amountCents: 1250, note: '示例商户', date: null });
  });

  it('keeps the 100 item limit when one image contains many rows and the provider returns nothing', async () => {
    await configureProvider();
    const ocrText = '微信支付账单\n' + '示例商户 | -10.00\n昨天 09:00\n'.repeat(101);
    const res = await app.inject({
      method: 'POST', url: '/api/v1/ai/bill-ocr/parse', headers: authed(),
      payload: { images: [{ index: 0, ocrText }] },
    });
    expect(res.statusCode).toBe(400);
    expect(res.json().error.code).toBe('AI_INPUT_INVALID');
  });

  it('recovers the clipped first message without mixing an intervening refund or losing the next card', async () => {
    await configureProvider();
    fetchResponder = () => chatJson({ items: [
      { type: 'expense', amountYuan: '12.00', note: '示例餐厅', date: '2026-12-20 11:30' },
    ] });
    const { items } = await parseScreens([
      '微信支付', '¥5.60', '收款方 | 示例小店', '付款时间 | 2026 年 12 月 19 日 08：12', '查看账单详情',
      '退款到账通知', '¥8.00', '退款金额 | 8.00', '退款时间 | 2026年12月19日 09:20',
      '支付凭证', '¥12.00', '收款方 | 示例餐厅', '支付方式 | 储蓄卡', '查看账单详情',
    ].join('\n'));
    expect(items).toHaveLength(2);
    expect(items[0]).toMatchObject({ amountCents: 560, note: '示例小店', date: Date.parse('2026-12-19T08:12:00+08:00') });
    expect(items[1]).toMatchObject({ amountCents: 1200, note: '示例餐厅', date: null, accountId: null });
  });

  it('pairs right-column amounts that Vision placed just above the merchant', async () => {
    await configureProvider();
    const { items } = await parseScreens('全部账单\n-9.90\n示例咖啡店\n今天 08:15\n-23.60\n示例餐厅\n昨天 12:00');
    expect(items).toHaveLength(2);
    expect(items[0]).toMatchObject({ note: '示例咖啡店', amountCents: 990, date: Date.parse('2026-12-22T08:15:00+08:00') });
    expect(items[1]).toMatchObject({ note: '示例餐厅', amountCents: 2360, date: Date.parse('2026-12-21T12:00:00+08:00') });
  });

  it('keeps a date with its own row when Vision puts a payment method beside it and the next amount above its merchant', async () => {
    await configureProvider();
    const { items } = await parseScreens([
      '微 信 | 支 付 账 单', '示例餐厅 | -18.00', '今天 11:30 | 微信零钱',
      '-30.00', '示例书店', '12月20日 10:15 | 储蓄卡',
      '示例小店 | 5.20', '昨天 08:01 | 微信零钱',
      '示例商铺 | -9.00', '12月19日 07:45 | 支付失败',
    ].join('\n'), '账单\n示例餐厅 | -18.00\n今天 11:30');
    expect(items.map((i) => [i.note, i.amountCents, i.type, i.date])).toEqual([
      ['示例餐厅', 1800, 0, Date.parse('2026-12-22T11:30:00+08:00')],
      ['示例书店', 3000, 0, Date.parse('2026-12-20T10:15:00+08:00')],
      ['示例小店', 520, null, Date.parse('2026-12-21T08:01:00+08:00')],
      ['示例餐厅', 1800, 0, Date.parse('2026-12-22T11:30:00+08:00')],
    ]);
    expect(items.every((i) => i.accountId === null && !i.defaultSelected)).toBe(true);
    expect(items[3]?.duplicateInBatch?.matchedCandidateId).toBe(items[0]?.candidateId);
  });

  it('separates consecutive vouchers with split headings and ignores intervening refund and transfer messages', async () => {
    await configureProvider();
    const { items } = await parseScreens([
      '微 信 | 支 付 凭 证', '￥12.50', '收款方 | 示例商户', '付款时间 | 2026年12月20日 10:15', '申请退款',
      '退款 | 到账通知', '退款金额 | ￥5.00',
      '转 账 | 通 知', '￥15.00', '交易时间 | 2026年12月21日 09:00',
      '微 信 | 支 付 凭 证', '￥20.50', '收款方 | 示例商户乙', '付款时间 | 15:00',
    ].join('\n'));
    expect(items).toMatchObject([
      { note: '示例商户', amountCents: 1250, date: Date.parse('2026-12-20T10:15:00+08:00') },
      { note: '示例商户乙', amountCents: 2050, date: null, defaultSelected: false },
    ]);
  });

  it('does not turn a failed list row or transfer notice into a payment when the model returns one', async () => {
    await configureProvider();
    fetchResponder = () => chatJson({ items: [{
      type: 'expense', amountYuan: '9.00', note: '示例商铺', date: '2026-12-19 07:45',
      categoryId: 'builtin-expense-food', accountId: 'builtin-default-account',
    }] });
    const { items } = await parseScreens(
      '账单\n示例商铺 | -9.00\n12月19日 07:45 | 支付失败',
      '微信支付\n转 账 | 通 知\n￥9.00\n交易时间 | 2026年12月19日 07:45',
      '微信支付\n支付凭证\n￥9.00\n收款方 | 示例商铺\n交易关闭',
    );
    expect(items).toEqual([]);
  });

  it('retains the clock when date and time are in separate columns, including a third status column', async () => {
    await configureProvider();
    const { items } = await parseScreens(
      '账单\n示例餐厅 | -9.00\n12月20日 | 08:15:16\n示例书店 | -6.00\n12月19日 | 15:27 | 微信零钱',
    );
    expect(items.map((i) => i.date)).toEqual([
      Date.parse('2026-12-20T08:15:16+08:00'),
      Date.parse('2026-12-19T15:27:00+08:00'),
    ]);
  });

  it('keeps refunds and transfers in the status column separate from ordinary payments', async () => {
    await configureProvider();
    const { items } = await parseScreens([
      '微信支付账单', '示例餐厅 | -8.00', '今天 08:00 | 已全额退款',
      '示例餐厅 | +8.00', '今天 09:00 | 退款到账',
      '示例商户 | -12.00', '今天 09:30 | 转账成功',
      '示例小店 | +1.00', '今天 09:45 | 退款',
      '示例书店 | -9.50', '今天 10:00',
    ].join('\n'), '微信支付\n支付凭证\n￥19.00\n收款方 | 示例餐厅\n已申请退款');
    expect(items).toMatchObject([
      { note: '示例餐厅', amountCents: 800, type: 1, isRefundCandidate: true, defaultSelected: false },
      { note: '示例小店', amountCents: 100, type: 1, isRefundCandidate: true, defaultSelected: false },
      { note: '示例书店', amountCents: 950, type: 0, isRefundCandidate: false },
    ]);
  });

  it('reads a title-cropped voucher even when the displayed payment card made the source hint bank', async () => {
    await configureProvider();
    const response = await app.inject({
      method: 'POST', url: '/api/v1/ai/bill-ocr/parse', headers: authed(),
      payload: { timeZone: 'Asia/Shanghai', images: [{
        index: 0, sourceHint: 'bank',
        ocrText: '支付凭证\n-￥19.90\n付款时间 | 12月19日 11:35\n收款方 | 示例咖啡店\n支付方式 | 储蓄卡\n申请退款',
      }] },
    });
    expect(response.statusCode).toBe(200);
    expect(response.json().items).toMatchObject([{
      type: 0, amountCents: 1990, note: '示例咖啡店', accountId: null, date: Date.parse('2026-12-19T11:35:00+08:00'),
    }]);
  });

  it('checks a reviewed multi-row screenshot against the ledger after an idempotent batch commit', async () => {
    await configureProvider();
    const list = '账单\n示例早餐店 | -10.30\n12月20日 08:20\n示例面馆 | -13.60\n12月19日 12:05';
    const { items } = await parseScreens(list);
    expect(items).toHaveLength(2);
    expect(items.every((item) => item.ledgerDuplicates.length === 0)).toBe(true);
    const operationId = crypto.randomUUID();
    const payload = {
      operationId,
      items: items.map(({ type, amountCents, date, note }) => ({
        type, amountCents, date, note, tags: [], categoryId: 'builtin-expense-food', accountId: 'builtin-default-account',
      })),
    };
    for (let i = 0; i < 2; i++) {
      const res = await app.inject({ method: 'POST', url: '/api/v1/transactions/batch', headers: authed(), payload });
      expect(res.statusCode).toBe(201);
      expect(res.json()).toMatchObject({ operationId, count: 2 });
    }
    const repeated = await parseScreens(list);
    expect(repeated.items).toHaveLength(2);
    for (const item of repeated.items) {
      expect(item.defaultSelected).toBe(false);
      expect(item.ledgerDuplicates).toMatchObject([{ note: item.note, amountCents: item.amountCents, date: item.date }]);
    }
    expect(db.prepare('SELECT COUNT(*) AS n, SUM(amount_cents) AS cents FROM transactions').get()).toEqual({ n: 2, cents: 2390 });
  });

  it('enforces auth, CSRF, and input bounds before calling provider', async () => {
    await configureProvider();
    expect(
      (
        await app.inject({
          method: 'POST',
          url: '/api/v1/ai/bill-ocr/parse',
          headers: CSRF,
          payload: { images: [{ index: 0, ocrText: 'a' }] },
        })
      ).statusCode,
    ).toBe(401);
    expect(
      (
        await app.inject({
          method: 'POST',
          url: '/api/v1/ai/bill-ocr/parse',
          headers: { Cookie: `${SESSION_COOKIE}=${cookie}` },
          payload: { images: [{ index: 0, ocrText: 'a' }] },
        })
      ).statusCode,
    ).toBe(403);

    for (const badPayload of [
      { images: [] },
      { images: Array.from({ length: 11 }, (_, i) => ({ index: i, ocrText: 'line' })) },
      { images: [{ index: 0, ocrText: '   ' }] },
      { images: [{ index: 0, ocrText: 'a' }, { index: 0, ocrText: 'b' }] },
      { images: [{ index: 0, ocrText: 'a', sourceHint: 'unknown' }] },
      { images: [{ index: 0, ocrText: 'a' }], timeZone: 'Invalid/Zone_Name' },
    ]) {
      const res = await app.inject({
        method: 'POST',
        url: '/api/v1/ai/bill-ocr/parse',
        headers: authed(),
        payload: badPayload,
      });
      expect(res.statusCode).toBe(400);
      expect(res.json().error.code).toBe('AI_INPUT_INVALID');
    }
    expect(fetchCalls).toHaveLength(0);
  });

  it('extracts multi-image bills, flags cross-image overlap, ledger duplicates, refunds, and missing non-leaf/deleted ids without writing ledger', async () => {
    await configureProvider('chat-completions');

    const dec19 = Date.parse('2026-12-19T00:00:00+08:00');
    const dec20 = Date.parse('2026-12-20T00:00:00+08:00');
    db.prepare(
      `INSERT INTO transactions (id, type, amount_cents, category_id, account_id, date, note, tags_json, is_refund, deleted, updated_at)
       VALUES ('tx-existing-1', 0, 4200, 'builtin-expense-transport', 'builtin-default-account', ?, '滴滴出行', '[]', 0, 0, ?)`,
    ).run(dec19, NOW);

    db.prepare(
      `INSERT INTO categories (id, name, type, icon, color, sort_order, is_builtin, parent_id, deleted, updated_at)
       VALUES ('cat-parent', '测试父类', 0, 'tag', '#000000', 99, 0, NULL, 0, ?)`,
    ).run(NOW);
    db.prepare(
      `INSERT INTO categories (id, name, type, icon, color, sort_order, is_builtin, parent_id, deleted, updated_at)
       VALUES ('cat-child', '测试子类', 0, 'tag', '#000000', 100, 0, 'cat-parent', 0, ?)`,
    ).run(NOW);

    fetchResponder = (callIndex) => {
      if (callIndex === 0) {
        return chatJson({
          items: [
            {
              type: 'expense',
              amountYuan: '19.90',
              date: '2026-12-20',
              note: '瑞幸咖啡（万象城店）',
              categoryId: 'builtin-expense-food',
              accountId: 'builtin-default-account',
              tags: ['咖啡'],
              isRefundCandidate: false,
              missing: [],
            },
            {
              type: 'expense',
              amountYuan: 42,
              date: '2026-12-19',
              note: '滴滴出行',
              categoryId: 'builtin-expense-transport',
              accountId: 'builtin-default-account',
              tags: [],
              isRefundCandidate: false,
              missing: [],
            },
            {
              type: 'income',
              amountYuan: '89.00',
              date: '2026-12-18',
              note: '淘宝退款',
              categoryId: 'builtin-income-refund',
              accountId: 'builtin-default-account',
              tags: [],
              isRefundCandidate: true,
              missing: [],
            },
          ],
        });
      }
      return chatJson({
        items: [
          {
            type: 'expense',
            amountYuan: '19.90',
            date: '2026-12-20',
            note: '瑞幸咖啡 万象城店',
            categoryId: 'builtin-expense-food',
            accountId: 'builtin-default-account',
            tags: [],
            isRefundCandidate: false,
            missing: [],
          },
          {
            type: 'expense',
            amountYuan: '25.00',
            date: '2026-02-30',
            note: '未知店铺',
            categoryId: 'cat-parent',
            accountId: 'deleted-acc',
            tags: [],
            isRefundCandidate: false,
            missing: [],
          },
        ],
      });
    };

    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: {
        images: [
          { index: 0, ocrText: '瑞幸咖啡（万象城店） 12-20 | -19.90\n滴滴出行 12-19 | -42.00', sourceHint: 'wechat' },
          { index: 1, ocrText: '瑞幸咖啡 万象城店 12-20 | -19.90\n未知店铺 | -25.00', sourceHint: 'wechat' },
        ],
        timeZone: 'Asia/Shanghai',
      },
    });

    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(fetchCalls).toHaveLength(2);
    expect(body.totalExtracted).toBe(5);
    expect(body.imageResults).toEqual([
      { imageIndex: 0, status: 'ok', extractedCount: 3, errorCode: null, errorMessage: null },
      { imageIndex: 1, status: 'ok', extractedCount: 2, errorCode: null, errorMessage: null },
    ]);

    expect(body.items[0]).toMatchObject({
      candidateId: 'img0-0',
      imageIndex: 0,
      type: 0,
      amountCents: 1990,
      date: dec20,
      categoryId: 'builtin-expense-food',
      accountId: 'builtin-default-account',
      isRefundCandidate: false,
      missing: [],
      duplicateInBatch: null,
      ledgerDuplicates: [],
      defaultSelected: true,
    });

    expect(body.items[1].defaultSelected).toBe(false);
    expect(body.items[1].ledgerDuplicates).toHaveLength(1);
    expect(body.items[1].ledgerDuplicates[0]).toMatchObject({
      id: 'tx-existing-1',
      amountCents: 4200,
      note: '滴滴出行',
    });

    expect(body.items[2].isRefundCandidate).toBe(true);
    expect(body.items[2].defaultSelected).toBe(false);

    expect(body.items[3].duplicateInBatch).toEqual({
      matchedCandidateId: 'img0-0',
      matchedImageIndex: 0,
    });
    expect(body.items[3].defaultSelected).toBe(false);

    expect(body.items[4].categoryId).toBeNull();
    expect(body.items[4].accountId).toBeNull();
    expect(body.items[4].date).toBeNull();
    expect(body.items[4].missing).toEqual(expect.arrayContaining(['category', 'account', 'date']));
    expect(body.items[4].defaultSelected).toBe(false);

    const txCount = (db.prepare('SELECT COUNT(*) AS n FROM transactions').get() as { n: number }).n;
    expect(txCount).toBe(1);
  });

  it('suggests unambiguous live categories for review without assuming an account or changing direction', async () => {
    await configureProvider();
    const add = db.prepare(
      `INSERT INTO categories (id, name, type, icon, color, sort_order, is_builtin, parent_id, deleted, updated_at)
       VALUES (?, ?, ?, 'tag', 0, 100, 0, ?, ?, ?)`,
    );
    add.run('parent', '生活', 0, null, 0, NOW);
    add.run('book', '书籍', 0, 'parent', 0, NOW);
    add.run('bonus', '稿费', 1, null, 0, NOW);
    add.run('removed', '过期分类', 0, null, 1, NOW);
    add.run('gym-a', '健身', 0, null, 0, NOW);
    add.run('gym-b', '健身', 0, 'parent', 0, NOW);
    const base = { type: 'expense', amountYuan: '10.00', date: '2026-12-19', accountId: 'builtin-default-account',
      note: '未知商户', tags: [], isRefundCandidate: false, missing: [], categoryId: null };
    fetchResponder = () => chatJson({ items: [
      { ...base, note: '瑞幸咖啡', missing: ['category'] },
      { ...base, note: '地铁', accountId: null, missing: ['account', 'category'] },
      { ...base, categoryId: ' 书籍 ' },
      { ...base, type: 'income', categoryName: '稿费' },
      { ...base, note: '咖啡', categoryId: '  book ' },
      { ...base, note: '健身' },
      { ...base, note: '地铁站咖啡' },
      { ...base, note: '生活' },
      { ...base, note: '过期分类' },
      { ...base, categoryId: 'bonus', note: '咖啡' },
      { ...base, type: null, note: '咖啡' },
      { ...base, type: 'income', note: '咖啡' },
      { ...base, type: 'income', isRefundCandidate: true, note: '售后退款' },
      { ...base, note: '购买书籍' },
      base,
    ] });
    const response = await app.inject({ method: 'POST', url: '/api/v1/ai/bill-ocr/parse', headers: authed(),
      payload: { images: [{ index: 0, ocrText: '仅供测试的明细', sourceHint: 'auto' }], timeZone: 'Asia/Shanghai' } });
    expect(response.statusCode).toBe(200);
    const items = response.json().items;
    expect(items).toHaveLength(15);
    expect(items[0]).toMatchObject({ categoryId: 'builtin-expense-food', categorySuggested: true, missing: [], defaultSelected: false });
    expect(items[1]).toMatchObject({ categoryId: 'builtin-expense-transport', categorySuggested: true, missing: ['account'] });
    expect(items[2]).toMatchObject({ categoryId: 'book', categorySuggested: true, defaultSelected: false });
    expect(items[3]).toMatchObject({ categoryId: 'bonus', categorySuggested: true, defaultSelected: false });
    expect(items[4]).toMatchObject({ categoryId: 'book', defaultSelected: true });
    for (const index of [5, 6, 7, 8, 9, 10, 11, 14]) {
      expect(items[index]).toMatchObject({ categoryId: null, missing: expect.arrayContaining(['category']), defaultSelected: false });
    }
    expect(items[12]).toMatchObject({ categoryId: 'builtin-income-refund', isRefundCandidate: true, defaultSelected: false });
    expect(items[13]).toMatchObject({ categoryId: 'book', categorySuggested: true, defaultSelected: false });
    const prompt = JSON.stringify(fetchCalls[0]?.body);
    expect(prompt).toContain('parentName');
    expect(prompt).toContain('生活');
    expect(prompt).not.toContain('过期分类');
    expect(db.prepare('SELECT COUNT(*) AS n FROM transactions').get()).toEqual({ n: 0 });
  });

  it('rejects total extracted items over 100 without truncating', async () => {
    await configureProvider();
    fetchResponder = () =>
      chatJson({
        items: Array.from({ length: 101 }, (_, i) => ({
          type: 'expense',
          amountYuan: '10.00',
          date: '2026-12-20',
          note: `消费${i}`,
          categoryId: 'builtin-expense-food',
          accountId: 'builtin-default-account',
          tags: [],
          isRefundCandidate: false,
          missing: [],
        })),
      });

    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: { images: [{ index: 0, ocrText: '很多记录' }] },
    });
    expect(res.statusCode).toBe(400);
    expect(res.json().error.code).toBe('AI_INPUT_INVALID');
  });

  it('reports partial image failure while preserving succeeded images, and throws when all images fail', async () => {
    await configureProvider();
    fetchResponder = (idx) => {
      if (idx === 0) {
        return chatJson({
          items: [
            {
              type: 'expense',
              amountYuan: '15.00',
              date: '2026-12-20',
              note: '早餐',
              categoryId: 'builtin-expense-food',
              accountId: 'builtin-default-account',
              tags: [],
              isRefundCandidate: false,
              missing: [],
            },
          ],
        });
      }
      return new Response(
        JSON.stringify({ choices: [{ message: { content: 'not valid json {{{' } }] }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      );
    };

    const partial = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: {
        images: [
          { index: 0, ocrText: '早餐 -15.00' },
          { index: 1, ocrText: '乱码' },
        ],
      },
    });
    expect(partial.statusCode).toBe(200);
    const partialBody = partial.json();
    expect(partialBody.items).toHaveLength(1);
    expect(partialBody.imageResults[1]).toMatchObject({
      imageIndex: 1,
      status: 'failed',
      extractedCount: 0,
      errorCode: 'AI_RESPONSE_INVALID',
    });

    fetchResponder = () => new Response('upstream failure', { status: 502 });
    const allFailed = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: { images: [{ index: 0, ocrText: '早餐 -15.00' }] },
    });
    expect(allFailed.statusCode).toBe(502);
    expect(allFailed.json().error.code).toBe('AI_PROVIDER_ERROR');
  });

  it('supports responses and anthropic pure-text modes', async () => {
    await configureProvider('responses');
    fetchResponder = () =>
      new Response(
        JSON.stringify({
          output_text: JSON.stringify({
            items: [
              {
                type: 'expense',
                amountYuan: '22.50',
                date: '2026-12-20',
                note: '麦当劳',
                categoryId: 'builtin-expense-food',
                accountId: 'builtin-default-account',
                tags: [],
                isRefundCandidate: false,
                missing: [],
              },
            ],
          }),
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      );

    const r1 = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: { images: [{ index: 0, ocrText: '麦当劳 -22.50', sourceHint: 'alipay' }] },
    });
    expect(r1.statusCode).toBe(200);
    expect(r1.json().items[0].amountCents).toBe(2250);

    await configureProvider('anthropic');
    fetchResponder = () =>
      new Response(
        JSON.stringify({
          stop_reason: 'end_turn',
          content: [
            {
              type: 'text',
              text: JSON.stringify({
                items: [
                  {
                    type: 'expense',
                    amountYuan: '88.00',
                    date: '2026-12-20',
                    note: '超市购物',
                    categoryId: 'builtin-expense-food',
                    accountId: 'builtin-default-account',
                    tags: [],
                    isRefundCandidate: false,
                    missing: [],
                  },
                ],
              }),
            },
          ],
        }),
        { status: 200, headers: { 'content-type': 'application/json' } },
      );

    const r2 = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: { images: [{ index: 0, ocrText: '超市购物 -88.00', sourceHint: 'bank' }] },
    });
    expect(r2.statusCode).toBe(200);
    expect(r2.json().items[0].amountCents).toBe(8800);
  });

  it('matches same-day ledger duplicates with non-midnight timestamps and clears category on null type or unsafe amount', async () => {
    await configureProvider('chat-completions');
    const dec19WithTime = dayStart(2026, 11, 19) + 18 * 3_600_000 + 40 * 60_000;
    db.prepare(
      `INSERT INTO transactions (id, type, amount_cents, category_id, account_id, date, note, tags_json, is_refund, deleted, updated_at)
       VALUES ('tx-non-midnight', 0, 5600, 'builtin-expense-food', 'builtin-default-account', ?, '晚餐', '[]', 0, 0, ?)`,
    ).run(dec19WithTime, NOW);

    fetchResponder = () =>
      chatJson({
        items: [
          {
            type: 'expense',
            amountYuan: '56.00',
            date: '2026-12-19',
            note: '晚餐',
            categoryId: 'builtin-expense-food',
            accountId: 'builtin-default-account',
            tags: [],
            isRefundCandidate: false,
            missing: [],
          },
          {
            type: null,
            amountYuan: '1e18',
            date: '2026-12-19',
            note: '异常记录',
            categoryId: 'builtin-income-refund',
            accountId: 'builtin-default-account',
            tags: [],
            isRefundCandidate: false,
            missing: [],
          },
        ],
      });

    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: { images: [{ index: 0, ocrText: '晚餐 -56.00' }] },
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();

    expect(body.items[0].ledgerDuplicates).toHaveLength(1);
    expect(body.items[0].ledgerDuplicates[0].id).toBe('tx-non-midnight');
    expect(body.items[0].defaultSelected).toBe(false);

    expect(body.items[1].type).toBeNull();
    expect(body.items[1].categoryId).toBeNull();
    expect(body.items[1].amountCents).toBeNull();
    expect(body.items[1].missing).toEqual(expect.arrayContaining(['type', 'category', 'amount']));
  });

  it('uses the single payment timestamp before checking missing fields and ledger duplicates', async () => {
    await configureProvider();
    const paidAt = Date.parse('2026-12-19T23:56:08+08:00');
    db.prepare(
      "INSERT INTO transactions (id, type, amount_cents, category_id, account_id, date, note, tags_json, is_refund, deleted, updated_at) VALUES ('tx-paid', 0, 1250, 'builtin-expense-food', 'builtin-default-account', ?, '示例餐厅', '[]', 0, 0, ?)",
    ).run(paidAt, NOW);
    const item = {
      type: 'expense', amountYuan: '12.50', note: '示例餐厅', categoryId: 'builtin-expense-food',
      accountId: 'builtin-default-account', date: null, missing: ['date'],
    };
    const dates = [null, '2026-12-20', '2026-12-21 11:27'];
    fetchResponder = (index) => {
      const date = dates[index];
      return chatJson({ items: [date ? { ...item, date, missing: [] } : item] });
    };
    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: {
        timeZone: 'Asia/Shanghai',
        images: [
          { index: 0, ocrText: '00:03\n微信支付\n付款时间 | 2026年12月19日 23：56：08\n支付方式 | 零钱' },
          { index: 1, ocrText: '支付成功\n创建时间 2026-12-19 23:59\n支付时间：\n2026-12-20 | 00:02:07' },
          { index: 2, ocrText: '11:27\r\n账单详情\r\n 交易时间 2026/12/21\r\n9:05' },
        ],
      },
    });
    expect(res.statusCode).toBe(200);
    const { items } = res.json();
    expect(items[0].date).toBe(paidAt);
    expect(items[0].missing).not.toContain('date');
    expect(items[0].ledgerDuplicates).toMatchObject([{ id: 'tx-paid' }]);
    expect(items[0].defaultSelected).toBe(false);
    expect(items[1].date).toBe(Date.parse('2026-12-20T00:02:07+08:00'));
    expect(items[2].date).toBe(Date.parse('2026-12-21T09:05:00+08:00'));
  });

  it('does not borrow a status clock, unrelated date or ambiguous payment timestamp', async () => {
    await configureProvider();
    const item = { type: 'expense', amountYuan: '12.50', date: null, missing: ['date'] };
    const cases = [
      { ocrText: '12:36\n付款成功\n创建时间 2026-12-19 12:34', items: [item] },
      { ocrText: '付款时间 12:36:08', items: [item] },
      { ocrText: '支付时间 2026-02-30 12:36', items: [item] },
      { ocrText: '交易时间 2026-12-19 25:06', items: [item] },
      { ocrText: '付款时间 2026-12-19 12:36\n付款时间 2026-12-19 13:00', items: [item] },
      { ocrText: '退款到账\n支付时间 2026-12-19 12:36', items: [{ ...item, isRefundCandidate: true }] },
      { ocrText: '收款成功\n交易时间 2026-12-19 12:36', items: [{ ...item, type: 'income' }] },
      { ocrText: '支付时间 2026-12-19 12:36', items: [item, item] },
    ];
    fetchResponder = (index) => chatJson({ items: cases[index]?.items });
    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: { timeZone: 'Asia/Shanghai', images: cases.map(({ ocrText }, index) => ({ index, ocrText })) },
    });
    expect(res.statusCode).toBe(200);
    const { items } = res.json();
    expect(items).toHaveLength(cases.length + 1);
    for (const candidate of items) {
      expect(candidate.date).toBeNull();
      expect(candidate.missing).toContain('date');
      expect(candidate.defaultSelected).toBe(false);
    }
  });

  it('preserves real transaction timestamps (HH:mm / HH:mm:ss / ISO / epoch) in timeZone and matches ledger/cross-image duplicates accurately', async () => {
    await configureProvider('chat-completions');
    const existingMs = Date.parse('2026-12-19T18:40:00+08:00');
    db.prepare(
      `INSERT INTO transactions (id, type, amount_cents, category_id, account_id, date, note, tags_json, is_refund, deleted, updated_at)
       VALUES ('tx-timed-existing', 0, 3500, 'builtin-expense-food', 'builtin-default-account', ?, '海底捞', '[]', 0, 0, ?)`,
    ).run(existingMs, NOW);

    const epochInput = Date.parse('2026-12-20T11:20:30+08:00');
    fetchResponder = (callIndex) => {
      if (callIndex === 0) {
        return chatJson({
          items: [
            {
              type: 'expense',
              amountYuan: '19.90',
              date: '2026-12-20 14:35:18',
              note: '瑞幸咖啡',
              categoryId: 'builtin-expense-food',
              accountId: 'builtin-default-account',
              tags: [],
              isRefundCandidate: false,
              missing: [],
            },
            {
              type: 'expense',
              amountYuan: '19.90',
              date: '2026-12-20 09:05',
              note: '瑞幸咖啡',
              categoryId: 'builtin-expense-food',
              accountId: 'builtin-default-account',
              tags: [],
              isRefundCandidate: false,
              missing: [],
            },
            {
              type: 'expense',
              amountYuan: '35.00',
              date: '2026-12-19T18:40:12+08:00',
              note: '海底捞',
              categoryId: 'builtin-expense-food',
              accountId: 'builtin-default-account',
              tags: [],
              isRefundCandidate: false,
              missing: [],
            },
            {
              type: 'expense',
              amountYuan: '12.00',
              date: epochInput,
              note: '便利店',
              categoryId: 'builtin-expense-food',
              accountId: 'builtin-default-account',
              tags: [],
              isRefundCandidate: false,
              missing: [],
            },
            {
              type: 'expense',
              amountYuan: '8.00',
              date: '2026-12-20 25:00',
              note: '非法时间',
              categoryId: 'builtin-expense-food',
              accountId: 'builtin-default-account',
              tags: [],
              isRefundCandidate: false,
              missing: [],
            },
          ],
        });
      }
      return chatJson({
        items: [
          {
            type: 'expense',
            amountYuan: '19.90',
            date: '2026-12-20 14:35',
            note: '瑞幸咖啡',
            categoryId: 'builtin-expense-food',
            accountId: 'builtin-default-account',
            tags: [],
            isRefundCandidate: false,
            missing: [],
          },
          {
            type: 'expense',
            amountYuan: '19.90',
            date: '2026-12-20 20:15',
            note: '瑞幸咖啡',
            categoryId: 'builtin-expense-food',
            accountId: 'builtin-default-account',
            tags: [],
            isRefundCandidate: false,
            missing: [],
          },
        ],
      });
    };

    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/ai/bill-ocr/parse',
      headers: authed(),
      payload: {
        images: [
          { index: 0, ocrText: '瑞幸咖啡 12-20 14:35:18 | -19.90', sourceHint: 'wechat' },
          { index: 1, ocrText: '瑞幸咖啡 12-20 14:35 | -19.90\n瑞幸咖啡 12-20 20:15 | -19.90', sourceHint: 'wechat' },
        ],
        timeZone: 'Asia/Shanghai',
      },
    });

    expect(res.statusCode).toBe(200);
    const body = res.json();

    // Prompt carries real time instructions
    const systemContent = (fetchCalls[0]?.body as { messages?: Array<{ content?: string }> })?.messages?.[0]?.content ?? '';
    expect(systemContent).toContain('YYYY-MM-DD HH:mm');
    expect(systemContent).toContain('不要把手机状态栏时间');

    // Exact timestamps preserved (not truncated to 00:00)
    expect(body.items[0].date).toBe(Date.parse('2026-12-20T14:35:18+08:00'));
    expect(body.items[0].defaultSelected).toBe(true);
    expect(body.items[1].date).toBe(Date.parse('2026-12-20T09:05:00+08:00'));
    expect(body.items[2].date).toBe(Date.parse('2026-12-19T18:40:12+08:00'));
    expect(body.items[3].date).toBe(epochInput);

    // Same-day ledger duplicate still matches when candidate has non-midnight timestamp
    expect(body.items[2].ledgerDuplicates).toHaveLength(1);
    expect(body.items[2].ledgerDuplicates[0].id).toBe('tx-timed-existing');
    expect(body.items[2].defaultSelected).toBe(false);

    // Invalid clock time rejected into missing
    expect(body.items[4].date).toBeNull();
    expect(body.items[4].missing).toContain('date');

    // Cross-image overlap: 14:35 matches 14:35:18 (within 2 minutes), while 20:15 is a separate purchase
    expect(body.items[5].duplicateInBatch).toEqual({
      matchedCandidateId: 'img0-0',
      matchedImageIndex: 0,
    });
    expect(body.items[5].defaultSelected).toBe(false);
    expect(body.items[6].duplicateInBatch).toBeNull();
    expect(body.items[6].defaultSelected).toBe(true);
  });
});
