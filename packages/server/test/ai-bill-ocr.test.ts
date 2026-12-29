import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { dayStart } from '@jizhang/shared';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { SESSION_COOKIE } from '../src/plugins/auth.js';
import { AuthService } from '../src/services/auth-service.js';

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
