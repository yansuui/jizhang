import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { AuthService } from '../src/services/auth-service.js';
import { MasterDataService } from '../src/services/master-data-service.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { TransferService } from '../src/services/transfer-service.js';

const path = '/api/v1/stats/spending-habits';
const ai = '/api/v1/ai/spending-habits';
const month = '2026-11';
const query = '?kind=month&month=' + month;
const start = Date.parse('2026-11-01T00:00:00+08:00');
const day = 86_400_000;
const noon = start + day / 2;
const accountId = 'builtin-default-account';
const categoryId = 'builtin-expense-food';
const csrf = { 'x-requested-with': 'fetch' };
let db: Db;
let bills: TransactionService;
let app: FastifyInstance;
let cookie: string;
let userId: string;
let clock: number;
const now = () => clock;
let prompts: string[];
let provider: () => Response;
const answer = (picks: unknown) =>
  Response.json({ choices: [{ message: { content: JSON.stringify({ picks }) } }] });
const pick = { id: 'g0', focus: 'combined', review: 'dates' };

function spend(amountCents: number, date: number, fields = {}) {
  return bills.create({ accountId, categoryId, type: 0, date, amountCents, ...fields });
}
const get = (url: string) => app.inject({ url, headers: { cookie } });
async function read(url = path + query) {
  const response = await get(url);
  expect(response.statusCode).toBe(200);
  return response.json();
}
function drill(
  report: { revision: string; window: { calculatedAt: number } },
  group = 'all',
  side = 'current',
  offset = 0,
  suffix = query,
) {
  return (
    path +
    '/entries' +
    suffix +
    '&' +
    new URLSearchParams({
      revision: report.revision,
      at: String(report.window.calculatedAt),
      group,
      side,
      offset: String(offset),
    })
  );
}
function confirmation(report: { revision: string; window: { calculatedAt: number } }) {
  return {
    revision: report.revision,
    expectedUserId: userId,
    at: report.window.calculatedAt,
    kind: 'month',
    month,
  };
}
const post = (payload: Record<string, unknown>) =>
  app.inject({ method: 'POST', url: ai, headers: { cookie, ...csrf }, payload });

async function configure(overrides = {}) {
  const saved = await app.inject({
    method: 'PUT',
    url: '/api/v1/ai/config',
    headers: { cookie, ...csrf },
    payload: {
      enabled: true,
      mode: 'chat-completions',
      name: 'fixture',
      url: 'https://example.com/chat',
      model: 'example-placeholder',
      auth: { kind: 'none' },
      ...overrides,
    },
  });
  expect(saved.statusCode).toBe(200);
}
function populate() {
  for (const d of [-3, -2, -1, 0, 1, 2, 3]) {
    spend(d < 0 ? 100 : 150, noon + d * day, { note: '仅供原单核对' });
  }
}

beforeEach(async () => {
  clock = start + 35 * day;
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  bills = new TransactionService(db, { now });
  const config = loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    JIZHANG_USERNAME: 'fixture-user',
    JIZHANG_PASSWORD_HASH: 'example-placeholder',
    DATA_DIR: './data',
  });
  const authService = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now });
  userId = await authService.setPassword('fixture-user', 'fixture-token');
  prompts = [];
  provider = () => answer([pick]);
  const fetchImpl: typeof fetch = async (_, init) => {
    prompts.push(String(init?.body));
    return provider();
  };
  app = buildApp({ config, db, authService, secureCookies: false, now, fetchImpl });
  const login = await app.inject({
    method: 'POST',
    url: '/api/v1/auth/login',
    headers: csrf,
    payload: { username: 'fixture-user', password: 'fixture-token' },
  });
  const session = login.cookies[0]!;
  cookie = session.name + '=' + session.value;
});
afterEach(async () => {
  await app.close();
  db.close();
});

describe('spending habits and underlying expenses', () => {
  it('uses the same periods, sample, gross expense and refunds as reports for every filter', async () => {
    populate();
    db.prepare('INSERT INTO accounts (id,name,type,updated_at) VALUES (?,?,1,?)').run(
      'alt+cash',
      '其他',
      now(),
    );
    const a = spend(6000, start - 1);
    const b = spend(4000, start, { accountId: 'alt+cash' });
    bills.create({
      accountId,
      categoryId: 'builtin-income-refund',
      date: noon,
      type: 1,
      amountCents: 3000,
      isRefund: true,
      refundLinkedTxIds: [a.id, b.id],
    });
    bills.create({
      accountId,
      categoryId: 'builtin-income-other',
      date: noon,
      type: 1,
      amountCents: 800_000,
    });
    new TransferService(db, { now }).create({
      fromAccountId: accountId,
      toAccountId: 'alt+cash',
      date: noon,
      amountCents: 900,
    });
    for (const suffix of [
      query,
      '?kind=year&year=2026',
      '?kind=custom&start=2026-10-30&end=2026-11-01',
      '?kind=last30',
      '?kind=month',
      query + '&accountId=alt%2Bcash',
      query + '&accountId=' + accountId,
    ]) {
      const report = await read('/api/v1/stats/report' + suffix);
      const result = await read(path + suffix);
      expect(result).toMatchObject({
        userId,
        accountId: report.accountId,
        window: report.window,
        previousWindow: report.previousWindow,
        total: {
          current: { count: report.summary.expenseCount, amountCents: report.summary.expenseCents },
          previous: { amountCents: report.previous.expenseCents },
        },
        current: {
          netConsumptionCents: report.summary.netConsumptionCents,
          refundIncomeCents: report.summary.refundIncomeCents,
        },
        previous: {
          netConsumptionCents: report.previous.netConsumptionCents,
          refundIncomeCents: report.previous.refundIncomeCents,
        },
      });
      const entries = await read(drill(result, 'all', 'current', 0, suffix));
      expect(entries.total).toBe(report.summary.expenseCount);
      for (const cat of report.expenseCategories) {
        const group = await read(drill(result, 'category:' + cat.categoryId, 'current', 0, suffix));
        expect(group.amountCents).toBe(cat.amountCents);
      }
    }
    expect(await read()).toMatchObject({
      current: { refundIncomeCents: 3000, netConsumptionCents: 1600 },
      total: { current: { count: 5, amountCents: 4600 } },
    });
    expect(prompts).toEqual([]);
  });

  it('preserves exact boundaries and the previous interval when the clock advances', async () => {
    const at = now();
    const first = spend(100, at - 30 * day);
    const prior = spend(75, at - 30 * day - 1);
    const entering = spend(90, at);
    const report = await read(path + '?kind=last30');
    clock++;
    expect(await read(path + '?kind=last30&at=' + at)).toEqual(report);
    expect((await read(drill(report, 'unknown', 'current', 0, '?kind=last30'))).items[0].id).toBe(
      first.id,
    );
    expect((await read(drill(report, 'evening', 'previous', 0, '?kind=last30'))).items[0].id).toBe(
      prior.id,
    );
    // Both edges move forward. The new expense enters as the first leaves.
    const moved = await read(path + '?kind=last30');
    expect(moved.total).toMatchObject({
      current: { count: 1, amountCents: 90 },
      previous: { count: 2, amountCents: 175 },
    });
    expect((await read(drill(moved, 'all', 'current', 0, '?kind=last30'))).items[0].id).toBe(
      entering.id,
    );
  });

  it('paginates the full matching group with stable ordering and rejects changed versions', async () => {
    const ids = Array.from(
      { length: 51 },
      () => spend(99, noon, { note: '不应出现在汇总或列表' }).id,
    ).sort();
    spend(500, start);
    const report = await read();
    const first = await read(drill(report, 'afternoon'));
    const next = drill(report, 'afternoon', 'current', 50);
    const last = await read(next);
    expect(first).toMatchObject({ total: 51, amountCents: 5049, offset: 0, limit: 50 });
    expect([...first.items, ...last.items].map((item) => item.id)).toEqual(ids);
    expect(JSON.stringify([first, report])).not.toContain('不应出现在汇总或列表');
    bills.softDelete(ids[0]!);
    expect((await get(next)).statusCode).toBe(409);
    expect((await read()).total.current.count).toBe(51);
    bills.restore(ids[0]!);
    expect((await read()).total.current.count).toBe(52);
    expect((await get(next)).statusCode).toBe(409);
  });

  it('isolates partial, future and date-only data and preserves historical categories', async () => {
    const future = spend(199, now());
    db.prepare('UPDATE transactions SET date = ? WHERE id = ?').run(now() + day, future.id);
    db.prepare('UPDATE categories SET deleted = 1 WHERE id = ?').run(categoryId);
    const report = await read(path + '?kind=month');
    expect(report.current.futureCount).toBe(1);
    expect(report.total.current.weeklyHundredths).toBeNull();
    expect(report.categories[0].title).not.toBe(categoryId);
    expect(report.slots.at(-1).current.count).toBe(1);
    expect(report.total.change).toBeNull();
  });

  it('validates authentication, CSRF, filters, pages, account and frozen clock', async () => {
    const report = await read();
    const page = drill(report);
    expect((await get(path + query)).headers['cache-control']).toContain('no-store');
    for (const url of [path + query, page])
      expect((await app.inject({ url })).statusCode).toBe(401);
    expect(
      (await app.inject({ url: ai, method: 'POST', headers: csrf, payload: {} })).statusCode,
    ).toBe(401);
    expect(
      (await app.inject({ url: ai, method: 'POST', headers: { cookie }, payload: {} })).statusCode,
    ).toBe(403);
    for (const url of [
      path,
      path + '?kind=custom&start=2026-02-29&end=2026-03-01',
      path + query + '&accountId=',
      path + query + '&month=2026-10',
      path + query + '&extra=1',
      path + query + '&at=' + (now() + 1),
      path + query + '&at=abc',
      page + '&side=previous',
      drill(report, 'noGroup'),
      drill(report, 'all', 'current', -1),
    ]) {
      expect((await get(url)).statusCode).toBe(400);
    }
    expect((await get(page + '&accountId=' + accountId)).statusCode).toBe(409);
    expect((await post({ ...confirmation(report), picks: [] })).statusCode).toBe(400);
    expect((await post({ ...confirmation(report), expectedUserId: 'other' })).statusCode).toBe(409);
    expect(prompts).toHaveLength(0);
  });

  it('rejects an unsafe sum without returning rounded figures', async () => {
    const row = spend(1, start);
    spend(1, noon);
    db.prepare('UPDATE transactions SET amount_cents = ? WHERE id = ?').run(
      Number.MAX_SAFE_INTEGER,
      row.id,
    );
    expect((await get(path + query)).statusCode).toBe(400);
  });
});

describe('optional AI review', () => {
  it('gives an input-only custom provider the anonymized evidence and the selection contract', async () => {
    populate();
    await configure({
      mode: 'custom',
      bodyTemplate: '{"prompt":"{{input}}"}',
      responsePath: 'result',
    });
    provider = () => Response.json({ result: { picks: [pick] } });
    const report = await read();
    const result = await post(confirmation(report));
    expect(result.statusCode).toBe(200);
    const prompt: string = JSON.parse(prompts[0]!).prompt;
    expect(prompt).toContain('weeklyHundredths');
    expect(prompt).toContain('"amountCents":600');
    expect(prompt).toContain('"picks"');
    for (const forbidden of [accountId, categoryId, '仅供原单核对', report.revision, userId])
      expect(prompt).not.toContain(forbidden);
  });

  it('does not present blind picks when a custom template sends no data', async () => {
    populate();
    await configure({
      mode: 'custom',
      bodyTemplate: '{"model":"{{model}}"}',
      responsePath: 'result',
    });
    provider = () => Response.json({ result: { picks: [pick] } });
    const report = await read();
    const result = await post(confirmation(report));
    expect(result.statusCode).toBe(400);
    expect(result.json().error.code).toBe('AI_CONFIG_INVALID');
    expect(prompts).toHaveLength(0);
    expect(await read()).toEqual(report);
  });

  it('preserves custom structured facts without including amounts in provider URLs', async () => {
    populate();
    const custom = {
      mode: 'custom',
      bodyTemplate: '{"input":"{{input}}","summary":{{facts}},"schema":{{responseSchema}}}',
      responsePath: 'result',
    };
    await configure(custom);
    provider = () => Response.json({ result: { picks: [pick] } });
    const request = confirmation(await read());
    expect((await post(request)).statusCode).toBe(200);
    const body = JSON.parse(prompts[0]!);
    expect(body.summary.groups[0].current.amountCents).toBe(600);
    expect(body.schema.required).toEqual(['picks']);
    expect(body.input).not.toContain('amountCents');
    for (const overrides of [
      { url: 'https://example.com/chat?summary={{facts}}' },
      { method: 'GET' },
      { bodyTemplate: '{"{{facts}}":"no summary"}' },
    ]) {
      await configure({ ...custom, ...overrides });
      expect((await post(request)).json().error.code).toBe('AI_CONFIG_INVALID');
    }
    expect(prompts).toHaveLength(1);
  });

  it.each(['responses', 'anthropic'])('supports the %s response envelope', async (mode) => {
    populate();
    await configure({ mode });
    const text = JSON.stringify({ picks: [pick] });
    provider = () =>
      Response.json(
        mode === 'responses'
          ? { status: 'completed', output_text: text }
          : { stop_reason: 'end_turn', content: [{ type: 'text', text }] },
      );
    const response = await post(confirmation(await read()));
    expect(response.statusCode).toBe(200);
    expect(response.json().picks[0]).toEqual({
      groupId: 'all',
      focus: 'combined',
      review: 'dates',
    });
    expect(prompts[0]).toContain('weeklyHundredths');
    expect(prompts[0]).not.toContain(categoryId);
  });

  it('sends anonymous aggregates only on demand and returns grounded selections without writes', async () => {
    await configure();
    populate();
    db.prepare('UPDATE categories SET name = ? WHERE id = ?').run(
      '这段分类文字不能发给模型',
      categoryId,
    );
    db.prepare('UPDATE accounts SET name = ? WHERE id = ?').run('私有账户名称', accountId);
    const before = db.prepare('SELECT total_changes() AS total').get();
    const report = await read();
    expect(prompts).toHaveLength(0);
    provider = () =>
      answer([
        pick,
        { id: 'g1', focus: 'frequency', review: 'repeat' },
        { id: 'g2', focus: 'average', review: 'large' },
      ]);
    const response = await post(confirmation(report));
    expect(response.statusCode).toBe(200);
    expect(response.json()).toEqual({
      userId,
      revision: report.revision,
      picks: [
        { groupId: 'all', focus: 'combined', review: 'dates' },
        { groupId: 'category:' + categoryId, focus: 'frequency', review: 'repeat' },
        { groupId: 'afternoon', focus: 'average', review: 'large' },
      ],
    });
    expect(prompts).toHaveLength(1);
    for (const forbidden of [
      userId,
      categoryId,
      accountId,
      '仅供原单核对',
      '这段分类文字不能发给模型',
      '私有账户名称',
      report.revision,
    ]) {
      expect(prompts[0]).not.toContain(forbidden);
    }
    expect(prompts[0]).toContain('weeklyHundredths');
    expect(prompts[0]).toContain('600');
    expect(db.prepare('SELECT total_changes() AS total').get()).toEqual(before);
  });

  it('refuses insufficient evidence, unfinished periods and stale confirmation before provider access', async () => {
    await configure();
    const empty = await read();
    expect((await post(confirmation(empty))).statusCode).toBe(400);
    spend(200, start);
    spend(300, start - 1);
    expect((await post(confirmation(empty))).statusCode).toBe(409);
    expect((await post(confirmation(await read()))).statusCode).toBe(400);
    populate();
    for (const d of [30, 31, 32]) spend(200, noon + day * d);
    const current = await read(path + '?kind=month');
    expect((await post({ ...confirmation(current), month: '2026-12' })).statusCode).toBe(400);
    expect(prompts).toHaveLength(0);
  });

  it('does not ask a provider to explain unchanged samples or a midnight pattern', async () => {
    await configure();
    const suffix = '?kind=custom&start=2026-11-01&end=2026-11-30';
    const request = async () => {
      const report = await read(path + suffix);
      return post({
        at: report.window.calculatedAt,
        revision: report.revision,
        expectedUserId: userId,
        kind: 'custom',
        start: '2026-11-01',
        end: '2026-11-30',
      });
    };
    for (const d of [0, 1, 2, -30, -29, -28]) spend(1200, start + d * day);
    expect((await request()).statusCode).toBe(400);
    expect(prompts).toHaveLength(0);
    spend(1200, start + day * 3);
    // Frequency changed, but identical amounts do not support a change in average.
    provider = () => answer([{ id: 'g0', focus: 'average', review: 'large' }]);
    expect((await request()).statusCode).toBe(502);
    provider = () => answer([{ id: 'g1', focus: 'frequency', review: 'dates' }]);
    expect((await request()).statusCode).toBe(200);
    expect(prompts.join('')).not.toContain('unknown');
    expect(prompts.join('')).not.toContain('night');
  });

  it('bounds model candidates without truncating the category report or suggesting sparse groups', async () => {
    await configure();
    populate();
    const catalog = new MasterDataService(db, { now });
    const ids = Array.from(
      { length: 13 },
      (_, i) =>
        catalog.createCategory({ name: '示例分类' + i, type: 0, icon: 'other', color: 0xff123456 })
          .id,
    );
    for (const [i, id] of ids.entries()) {
      const dates = i === 12 ? [-1, 0] : [-3, -2, -1, 0, 1, 2];
      for (const d of dates) spend(d < 0 ? 100 : 200 + i, noon + d * day, { categoryId: id });
    }
    const report = await read();
    expect(report.categories.length).toBe(14);
    const response = await post(confirmation(report));
    expect(response.statusCode).toBe(200);
    const system = JSON.parse(prompts[0]!).messages[0].content as string;
    const facts = JSON.parse(system.split('\n').find((line) => line.startsWith('{"days"'))!);
    expect(
      facts.groups.filter((g: { dimension: string }) => g.dimension === 'category'),
    ).toHaveLength(10);
    expect(system).not.toContain('示例分类');
    for (const id of ids) expect(system).not.toContain(id);
    for (const fact of facts.groups) {
      expect(fact.current.count).toBeGreaterThanOrEqual(3);
      expect(fact.previous.count).toBeGreaterThanOrEqual(3);
    }
    expect((await read(drill(report, 'category:' + ids[0]))).total).toBe(3);
  });

  it('rejects unknown, repeated or unsupported references, extra prose and unverified numbers', async () => {
    populate();
    await configure();
    const request = confirmation(await read());
    for (const picks of [
      [],
      [{ ...pick, id: 'g9' }],
      [pick, pick],
      [{ ...pick, text: '增加 999 元' }],
      [{ ...pick, focus: 'wrong' }],
      [{ ...pick, review: 'write' }],
      [{ id: 'g0' }],
    ]) {
      provider = () => answer(picks);
      const result = await post(request);
      expect(result.statusCode).toBe(502);
      expect(result.json().error.code).toBe('AI_RESPONSE_INVALID');
      expect(result.body).not.toContain('999');
    }
  });

  it('discards a late provider response after a bill changes even with an identical amount', async () => {
    populate();
    await configure();
    const request = confirmation(await read());
    provider = () => {
      db.prepare('UPDATE transactions SET date = date + 1').run();
      return answer([pick]);
    };
    expect((await post(request)).statusCode).toBe(409);
    expect(prompts).toHaveLength(1);
  });

  it('keeps the basic report available without AI, on upstream failure and on malformed JSON', async () => {
    populate();
    const report = await read();
    const request = confirmation(report);
    expect((await post(request)).json().error.code).toBe('AI_NOT_CONFIGURED');
    await configure();
    for (const status of [503, 200]) {
      provider = () => new Response('example-placeholder', { status });
      const failure = await post(request);
      expect(failure.statusCode).toBe(502);
      expect(failure.body).not.toContain('example-placeholder');
      expect(await read()).toEqual(report);
    }
  });
});
