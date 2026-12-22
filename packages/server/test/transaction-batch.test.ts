import Database from 'better-sqlite3';
import type { FastifyInstance } from 'fastify';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { SESSION_COOKIE } from '../src/plugins/auth.js';
import { AuthService } from '../src/services/auth-service.js';

const USERNAME = 'quiz';
const PASSWORD = 'correct horse battery staple';
const CSRF = { 'x-requested-with': 'fetch' } as const;
const NOW = Date.UTC(2026, 11, 22, 12, 0, 0);
const DAY = Date.UTC(2026, 11, 20, 0, 0, 0);

let db: Db;
let app: FastifyInstance;
let cookie: string;

function authed() {
  return { ...CSRF, Cookie: `${SESSION_COOKIE}=${cookie}` };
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
  const auth = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now: () => NOW });
  await auth.setPassword(USERNAME, PASSWORD);
  app = buildApp({
    db,
    config,
    now: () => NOW,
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

describe('POST /api/v1/transactions/batch', () => {
  it('enforces authentication and CSRF', async () => {
    const unauth = await app.inject({
      method: 'POST',
      url: '/api/v1/transactions/batch',
      headers: CSRF,
      payload: { operationId: '550e8400-e29b-41d4-a716-446655440000', items: [] },
    });
    expect(unauth.statusCode).toBe(401);

    const noCsrf = await app.inject({
      method: 'POST',
      url: '/api/v1/transactions/batch',
      headers: { Cookie: `${SESSION_COOKIE}=${cookie}` },
      payload: { operationId: '550e8400-e29b-41d4-a716-446655440000', items: [] },
    });
    expect(noCsrf.statusCode).toBe(403);
  });

  it('creates multiple transactions with fundPurpose atomically and replays idempotently', async () => {
    const operationId = '550e8400-e29b-41d4-a716-446655440001';
    const payload = {
      operationId,
      items: [
        {
          type: 0,
          amountCents: 1990,
          categoryId: 'builtin-expense-food',
          accountId: 'builtin-default-account',
          date: DAY,
          note: '瑞幸咖啡',
          tags: ['咖啡'],
          fundPurpose: 'joy',
        },
        {
          type: 0,
          amountCents: 4200,
          categoryId: 'builtin-expense-transport',
          accountId: 'builtin-default-account',
          date: DAY,
          note: '滴滴出行',
          tags: [],
          fundPurpose: 'essentials',
        },
      ],
    };

    const first = await app.inject({
      method: 'POST',
      url: '/api/v1/transactions/batch',
      headers: authed(),
      payload,
    });
    expect(first.statusCode).toBe(201);
    const body1 = first.json();
    expect(body1.operationId).toBe(operationId);
    expect(body1.count).toBe(2);
    expect(body1.items).toHaveLength(2);
    expect(body1.items[0].fundPurpose).toBe('joy');
    expect(body1.items[1].fundPurpose).toBe('essentials');

    const replay = await app.inject({
      method: 'POST',
      url: '/api/v1/transactions/batch',
      headers: authed(),
      payload,
    });
    expect(replay.statusCode).toBe(201);
    expect(replay.json()).toEqual(body1);

    const rowCount = (db.prepare('SELECT COUNT(*) AS n FROM transactions WHERE deleted = 0').get() as { n: number }).n;
    expect(rowCount).toBe(2);

    const mismatch = await app.inject({
      method: 'POST',
      url: '/api/v1/transactions/batch',
      headers: authed(),
      payload: {
        operationId,
        items: [{ ...payload.items[0], amountCents: 2990 }],
      },
    });
    expect(mismatch.statusCode).toBe(409);
    expect(mismatch.json().error.code).toBe('FINANCIAL_OPERATION_MISMATCH');
  });

  it('rolls back entire batch when any item fails validation and reports 1-based row index', async () => {
    const operationId = '550e8400-e29b-41d4-a716-446655440002';
    const res = await app.inject({
      method: 'POST',
      url: '/api/v1/transactions/batch',
      headers: authed(),
      payload: {
        operationId,
        items: [
          {
            type: 0,
            amountCents: 1990,
            categoryId: 'builtin-expense-food',
            accountId: 'builtin-default-account',
            date: DAY,
            note: '有效第一条',
            fundPurpose: 'joy',
          },
          {
            type: 0,
            amountCents: 3500,
            categoryId: 'non-existent-category',
            accountId: 'builtin-default-account',
            date: DAY,
            note: '无效第二条',
          },
        ],
      },
    });
    expect(res.statusCode).toBe(400);
    expect(res.json().error.message).toContain('第 2 条');

    const txCount = (db.prepare('SELECT COUNT(*) AS n FROM transactions').get() as { n: number }).n;
    const opCount = (db.prepare('SELECT COUNT(*) AS n FROM financial_operations').get() as { n: number }).n;
    const purposeCount = (db.prepare('SELECT COUNT(*) AS n FROM financial_fund_purpose_events').get() as { n: number }).n;
    expect(txCount).toBe(0);
    expect(opCount).toBe(0);
    expect(purposeCount).toBe(0);
  });

  it('rejects empty items, >100 items, and invalid operationId', async () => {
    const invalidOp = await app.inject({
      method: 'POST',
      url: '/api/v1/transactions/batch',
      headers: authed(),
      payload: {
        operationId: 'not-a-uuid',
        items: [
          {
            type: 0,
            amountCents: 100,
            categoryId: 'builtin-expense-food',
            accountId: 'builtin-default-account',
            date: DAY,
          },
        ],
      },
    });
    expect(invalidOp.statusCode).toBe(400);

    const empty = await app.inject({
      method: 'POST',
      url: '/api/v1/transactions/batch',
      headers: authed(),
      payload: { operationId: '550e8400-e29b-41d4-a716-446655440003', items: [] },
    });
    expect(empty.statusCode).toBe(400);

    const tooMany = await app.inject({
      method: 'POST',
      url: '/api/v1/transactions/batch',
      headers: authed(),
      payload: {
        operationId: '550e8400-e29b-41d4-a716-446655440004',
        items: Array.from({ length: 101 }, () => ({
          type: 0,
          amountCents: 100,
          categoryId: 'builtin-expense-food',
          accountId: 'builtin-default-account',
          date: DAY,
        })),
      },
    });
    expect(tooMany.statusCode).toBe(400);
  });
});
