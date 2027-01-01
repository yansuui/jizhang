import { once } from 'node:events';
import { text } from 'node:stream/consumers';
import { setImmediate } from 'node:timers/promises';
import { parseCsv } from '@jizhang/shared';
import { expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import type { Db } from '../src/db/index.js';
import { openIdentityStore } from '../src/identity/store.js';
import { useFamilySpace, write, type FamilyGrant } from './helpers/family-space.js';

const f = useFamilySpace();
const columns = ['id', 'date', 'type', 'amountCents', 'accountName', 'categoryName'];
const range = { fromDay: '2025-01-01', toDay: '2025-01-02', columns };
const start = Date.parse('2024-12-31T16:00:00Z');
const end = Date.parse('2025-01-01T16:00:00Z');
const bill = {
  accountId: 'builtin-default-account',
  categoryId: 'builtin-expense-food',
  amountCents: 1234,
  date: start,
  type: 0,
  note: '共享备注不能进入导出',
};
const base = (s: FamilyGrant) => '/api/v1/spaces/' + s.spaceId;
const auditUrl = (s: FamilyGrant) => base(s) + '/audit?grantId=' + s.grantId;
const download = (s: FamilyGrant, payload: Record<string, unknown>) =>
  f.request(f.owner, 'POST', base(s) + '/exports', payload);

function withLedger<T>(s: FamilyGrant, work: (db: Db) => T): T {
  const db = f.identity.spaces.openActiveLedger(s.spaceId);
  try {
    return work(db);
  } finally {
    db.close();
  }
}

it('delivers empty exports once and confirms only metadata for a retry with the same grant', async () => {
  const s = await f.create();
  const payload = write(f.owner, s, range);
  const csv = await download(s, payload);
  expect(csv.statusCode, csv.body).toBe(200);
  expect(csv.headers).toMatchObject({
    'content-type': 'text/csv; charset=utf-8',
    'content-disposition': expect.stringContaining('attachment'),
    'cache-control': 'no-store',
    'x-space-id': s.spaceId,
    'x-grant-id': s.grantId,
    'x-user-id': f.owner.userId,
    'x-operation-id': payload.operationId,
  });
  expect(parseCsv(csv.body)).toEqual([columns]);
  const replay = await download(s, payload);
  expect(replay.statusCode).toBe(200);
  expect(replay.json()).toEqual({
    delivery: 'finished',
    rowCount: 0,
    userId: f.owner.userId,
    grantId: s.grantId,
    operationId: payload.operationId,
    spaceId: s.spaceId,
    fromDay: range.fromDay,
    toDay: range.toDay,
  });
  expect((await download(s, { ...payload, toDay: '2025-01-03' })).statusCode).toBe(409);
  const audit = await f.request(f.owner, 'GET', auditUrl(s));
  expect(audit.json().items).toMatchObject([
    {
      event: 'export',
      operationId: payload.operationId,
      rowCount: 0,
      delivery: 'finished',
      fromDay: range.fromDay,
      toDay: range.toDay,
    },
    { event: 'created' },
  ]);
  const same = write(f.owner, s, { ...bill, operationId: payload.operationId });
  expect((await f.request(f.owner, 'POST', base(s) + '/transactions', same)).statusCode).toBe(409);
  const other = await f.create();
  const independent = write(f.owner, other, { ...range, operationId: payload.operationId });
  expect(parseCsv((await download(other, independent)).body)).toEqual([columns]);
});

it('uses Beijing day boundaries and six shared fields without private, deleted or unsupported entries', async () => {
  const s = await f.create();
  const t = await f.create();
  const post = (space: FamilyGrant, fields: Partial<typeof bill>) =>
    f.request(
      f.owner,
      'POST',
      base(space) + '/transactions',
      write(f.owner, space, { ...bill, ...fields }),
    );
  expect(
    (await f.request(f.owner, 'POST', '/api/v1/transactions', { ...bill, note: '个人备注' }))
      .statusCode,
  ).toBe(201);
  expect((await post(t, { amountCents: 9500 })).statusCode).toBe(201);
  const first = await post(s, {});
  const last = await post(s, {
    date: end - 1,
    amountCents: 2301,
    type: 1,
    categoryId: 'builtin-income-other',
  });
  expect(first.statusCode, first.body).toBe(201);
  expect(last.statusCode, last.body).toBe(201);
  for (const date of [start - 1, end]) expect((await post(s, { date })).statusCode).toBe(201);
  const accountName = ' \t+1,"账户"\r\n下一行';
  const categoryName = '=1,"餐饮"\n下一行';
  withLedger(s, (db) => {
    db.prepare('UPDATE accounts SET name = ? WHERE id = ?').run(accountName, bill.accountId);
    db.prepare('UPDATE categories SET name = ? WHERE id = ?').run(categoryName, bill.categoryId);
    const add = db.prepare(
      'INSERT INTO transactions (id,date,type,amount_cents,category_id,account_id,deleted,is_refund,updated_at) VALUES (?,?,1,45,?,?,?,?,?)',
    );
    add.run('deleted', start, 'builtin-income-other', bill.accountId, 1, 0, start);
    add.run('salary', start, 'builtin-income-salary', bill.accountId, 0, 0, start);
    add.run('refund', start, 'builtin-income-refund', bill.accountId, 0, 0, start);
    add.run('flagged', start, 'builtin-income-other', bill.accountId, 0, 1, start);
  });
  const payload = write(f.owner, s, range);
  const csv = await download(s, payload);
  expect(csv.statusCode, csv.body).toBe(200);
  expect(parseCsv(csv.body)).toEqual([
    columns,
    [first.json().id, String(start), '0', '1234', "'" + accountName, "'" + categoryName],
    [last.json().id, String(end - 1), '1', '2301', "'" + accountName, '其他收入'],
  ]);
  const audit = await f.request(f.owner, 'GET', auditUrl(s));
  expect(audit.json().items[0]).toMatchObject({
    event: 'export',
    rowCount: 2,
    delivery: 'finished',
  });
  expect(audit.body).not.toContain(bill.note);
  expect(audit.body).not.toContain('下一行');
  expect(
    (await download(s, { ...payload, operationId: audit.json().items[1].operationId })).statusCode,
  ).toBe(409);
});

it('permits only owners and rejects ambiguous dates or unconfirmed columns without recording an export', async () => {
  const s = await f.create();
  const url = base(s) + '/exports';
  const editor = await f.join(s);
  expect((await f.request(f.other, 'GET', auditUrl(s))).statusCode).toBe(404);
  expect((await f.request(f.other, 'POST', url, write(f.other, s, range))).statusCode).toBe(404);
  const viewer = await f.join(s, f.other, 'viewer');
  for (const [user, scope] of [
    [f.member, editor],
    [f.other, viewer],
  ] as const) {
    expect((await f.request(user, 'GET', auditUrl(scope))).statusCode).toBe(403);
    expect((await f.request(user, 'POST', url, write(user, scope, range))).statusCode).toBe(403);
  }
  const payload = write(f.owner, s, range);
  const noCsrf = await f.app.inject({
    method: 'POST',
    url,
    headers: { cookie: f.owner.cookie },
    payload,
  });
  expect(noCsrf.statusCode).toBe(403);
  for (const patch of [
    { fromDay: '2025-02-29', toDay: '2025-03-04' },
    { toDay: range.fromDay },
    { toDay: '2024-12-31' },
    { fromDay: start },
    { fromDay: '2025-01-01T00:00:00+08:00' },
    { columns: undefined },
    { columns: [...columns, 'note'] },
    { columns: columns.slice().reverse() },
    { columns: columns.slice(1) },
    { format: 'sqlite' },
    { accountId: 'builtin-default-account' },
  ])
    expect((await download(s, { ...payload, ...patch })).statusCode, JSON.stringify(patch)).toBe(
      400,
    );
  expect(
    withLedger(s, (db) => db.prepare('SELECT COUNT(*) FROM space_exports').pluck().get()),
  ).toBe(0);
  expect((await download(s, payload)).statusCode).toBe(200);
});

function fillAuditPage(s: FamilyGrant) {
  withLedger(s, (db) => {
    db.prepare(
      "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<50) INSERT INTO space_audit(created_at,event,resource_id) SELECT ?, 'fixture', i FROM n",
    ).run(f.now);
  });
}

it('paginates audit events newest first, binding cursors to the authorized scope and audit version', async () => {
  const s = await f.create();
  const t = await f.create();
  fillAuditPage(s);
  const first = await f.request(f.owner, 'GET', auditUrl(s));
  expect(first.statusCode, first.body).toBe(200);
  expect(first.json().items).toHaveLength(50);
  expect(first.json().items[0].seq).toBe(51);
  expect(first.json().items[49].seq).toBe(2);
  const cursor = '&cursor=' + encodeURIComponent(first.json().nextCursor);
  const next = await f.request(f.owner, 'GET', auditUrl(s) + cursor);
  expect(next.json()).toMatchObject({
    userId: f.owner.userId,
    spaceId: s.spaceId,
    grantId: s.grantId,
    nextCursor: null,
    items: [
      {
        seq: 1,
        event: 'created',
        resourceId: s.spaceId,
        actorId: f.owner.userId,
        grantId: s.grantId,
        role: 'owner',
      },
    ],
  });
  expect((await f.request(f.owner, 'GET', auditUrl(t) + cursor)).statusCode).toBe(409);
  expect((await f.request(f.owner, 'GET', auditUrl(s) + '&limit=999')).statusCode).toBe(400);
  await download(s, write(f.owner, s, range));
  expect((await f.request(f.owner, 'GET', auditUrl(s) + cursor)).statusCode).toBe(409);
});

it('rolls back the audit event if registration fails and allows a corrected retry', async () => {
  const s = await f.create();
  withLedger(s, (db) => {
    db.exec(
      "CREATE TRIGGER blocked BEFORE INSERT ON space_exports BEGIN SELECT RAISE(ABORT,'fixture'); END",
    );
  });
  const payload = write(f.owner, s, range);
  expect((await download(s, payload)).statusCode).toBe(503);
  withLedger(s, (db) => {
    expect(db.prepare('SELECT COUNT(*) FROM space_audit').pluck().get()).toBe(1);
    db.exec('DROP TRIGGER blocked');
  });
  expect((await download(s, payload)).statusCode).toBe(200);
});

it('never replays CSV bytes if the delivery outcome could not be recorded', async () => {
  const s = await f.create();
  withLedger(s, (db) => {
    db.exec(
      "CREATE TRIGGER blocked BEFORE UPDATE ON space_exports BEGIN SELECT RAISE(ABORT,'fixture'); END",
    );
  });
  const payload = write(f.owner, s, range);
  expect(parseCsv((await download(s, payload)).body)).toEqual([columns]);
  const replay = await download(s, payload);
  expect(replay.headers['content-disposition']).toBeUndefined();
  expect(replay.json()).toMatchObject({ delivery: 'started', rowCount: 0 });
  expect((await f.request(f.owner, 'GET', auditUrl(s))).json().items).toMatchObject([
    { event: 'export', operationId: payload.operationId, delivery: 'started' },
    { event: 'created' },
  ]);
});

// Exceed the page size and the stream's writable high-water mark.
function bulk(s: FamilyGrant) {
  withLedger(s, (db) => {
    db.prepare(
      "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<2048) INSERT INTO transactions(id,date,type,amount_cents,category_id,account_id,updated_at) SELECT printf('row-%04d', i), ?, 0, 1234, ?, ?, ? FROM n",
    ).run(start, bill.categoryId, bill.accountId, start);
  });
}

function streamCsv(s: FamilyGrant, payload: Record<string, unknown>, app = f.app) {
  return app.inject({
    method: 'POST',
    url: base(s) + '/exports',
    headers: { cookie: f.owner.cookie, 'x-requested-with': 'fetch' },
    payload,
    payloadAsStream: true,
  });
}

function secondPool(now = () => f.now) {
  const identityStore = openIdentityStore({ config: f.config, legacyDb: f.db, now: () => f.now });
  const app = buildApp({
    config: f.config,
    db: f.db,
    identityStore,
    now,
    maxSpaceContexts: 1,
  });
  app.addHook('onClose', async () => identityStore.close());
  return app;
}

it('rechecks a session expiring during generation before sending headers or any CSV data', async () => {
  const s = await f.create();
  const payload = write(f.owner, s, range);
  const observer = f.identity.spaces.openActiveLedger(s.spaceId);
  const state = observer.prepare('SELECT delivery FROM space_exports WHERE operation_id=?').pluck();
  const expiresAt = f.now + f.config.sessionTtlDays * 86400000;
  // The space clock runs after the request's session check. Wait for a committed
  // reservation on the other connection, then expire the session at that boundary.
  const peer = secondPool(() => {
    if (state.get(payload.operationId) === 'started') f.now = expiresAt;
    return f.now;
  });
  try {
    const response = await streamCsv(s, payload, peer);
    expect(f.now).toBe(expiresAt);
    expect(response.statusCode).toBe(401);
    expect(response.headers['content-disposition']).toBeUndefined();
    expect(await text(response.stream())).not.toContain(columns.join(','));
  } finally {
    await peer.close();
    observer.close();
  }
  const replay = await f.request(f.signIn(f.owner.userId), 'POST', base(s) + '/exports', payload);
  expect(replay.json()).toMatchObject({ delivery: 'interrupted' });
});

it('stops an active export when another instance logs out the requesting session', async () => {
  const s = await f.create();
  bulk(s);
  const payload = write(f.owner, s, range);
  const peer = secondPool();
  try {
    const response = await streamCsv(s, payload, peer);
    expect(response.statusCode).toBe(200);
    expect(response.stream().read().toString()).toContain('row-0001');
    const terminated = expect(text(response.stream())).rejects.toMatchObject({
      code: 'LIGHT_ECONNRESET',
    });
    expect((await f.request(f.owner, 'POST', '/api/v1/auth/logout')).statusCode).toBe(200);
    await terminated;
    expect((await download(s, payload)).statusCode).toBe(401);
    const replay = await f.request(f.signIn(f.owner.userId), 'POST', base(s) + '/exports', payload);
    expect(replay.json()).toMatchObject({ delivery: 'interrupted', rowCount: 2048 });
  } finally {
    await peer.close();
  }
});

it('stops when another instance corrects a later row without changing the row count', async () => {
  const s = await f.create();
  bulk(s);
  const last = { ...bill, date: end - 1 };
  const added = await f.request(
    f.owner,
    'POST',
    base(s) + '/transactions',
    write(f.owner, s, last),
  );
  expect(added.statusCode, added.body).toBe(201);
  const { id, updatedAt } = added.json();
  const payload = write(f.owner, s, range);
  const peer = secondPool();
  try {
    const res = await streamCsv(s, payload, peer);
    expect(res.statusCode).toBe(200);
    const terminated = expect(text(res.stream())).rejects.toMatchObject({
      code: 'LIGHT_ECONNRESET',
    });
    const changed = await f.request(
      f.owner,
      'PATCH',
      base(s) + '/transactions/' + id,
      write(f.owner, s, {
        ...last,
        amountCents: 4321,
        transactionId: id,
        expectedUpdatedAt: updatedAt,
      }),
    );
    expect(changed.statusCode, changed.body).toBe(200);
    await terminated;
    expect((await download(s, payload)).json()).toMatchObject({
      delivery: 'interrupted',
      rowCount: 2049,
    });
  } finally {
    await peer.close();
  }
});

it('releases an interrupted response and never resumes its bytes on retry', async () => {
  const s = await f.create();
  const other = await f.create();
  fillAuditPage(s);
  bulk(s);
  const payload = write(f.owner, s, range);
  const peer = secondPool();
  try {
    const inspectOther = () =>
      peer.inject({ method: 'GET', url: auditUrl(other), headers: { cookie: f.owner.cookie } });
    const res = await streamCsv(s, payload, peer);
    expect(res.statusCode).toBe(200);
    expect(res.stream().read().toString()).toContain('row-0001');
    expect((await inspectOther()).statusCode).toBe(503);
    expect((await download(s, payload)).json()).toMatchObject({
      delivery: 'started',
      rowCount: 2048,
    });
    const audit = (await f.request(f.owner, 'GET', auditUrl(s))).json();
    expect(audit.items[0]).toMatchObject({ event: 'export', delivery: 'started' });
    expect(audit.nextCursor).toBeTypeOf('string');
    const closed = once(res.raw.res, 'close');
    res.raw.res.destroy();
    await closed;
    await setImmediate();
    expect((await inspectOther()).statusCode).toBe(200);
    const stale = await f.request(f.owner, 'GET', auditUrl(s) + '&cursor=' + audit.nextCursor);
    expect(stale.statusCode).toBe(409);
  } finally {
    await peer.close();
  }
  const replay = await download(s, payload);
  expect(replay.json()).toMatchObject({ delivery: 'interrupted', rowCount: 2048 });
  const fresh = await download(s, write(f.owner, s, range));
  const rows = parseCsv(fresh.body);
  expect(rows).toHaveLength(2049);
  expect(new Set(rows.slice(1).map((row) => row[0])).size).toBe(2048);
});

it('stops CSV delivery on ownership transfer from another connection and denies replay to the former owner', async () => {
  const s = await f.create();
  const member = await f.join(s);
  bulk(s);
  const offer = await f.request(
    f.owner,
    'POST',
    base(s) + '/members/' + f.member.userId + '/actions',
    write(f.owner, s, {
      action: 'transfer',
      memberId: f.member.userId,
      targetGrantId: member.grantId,
    }),
  );
  expect(offer.statusCode, offer.body).toBe(200);
  const completed = write(f.owner, s, range);
  expect(parseCsv((await download(s, completed)).body)).toHaveLength(2049);
  const payload = write(f.owner, s, range);
  const peer = secondPool();
  try {
    const res = await streamCsv(s, payload, peer);
    expect(res.statusCode).toBe(200);
    const first = res.stream().read().toString();
    expect(first).toContain('row-0001');
    expect(first).not.toContain('row-2048');
    const terminated = expect(text(res.stream())).rejects.toMatchObject({
      code: 'LIGHT_ECONNRESET',
    });
    const accept = await f.request(
      f.member,
      'POST',
      base(s) + '/actions',
      write(f.member, member, { action: 'accept-transfer', transferId: offer.json().transferId }),
    );
    expect(accept.statusCode, accept.body).toBe(200);
    await terminated;
    expect((await download(s, completed)).statusCode).toBe(409);
    expect((await download(s, payload)).statusCode).toBe(409);
    expect((await f.request(f.owner, 'GET', auditUrl(s))).statusCode).toBe(409);
    const current = { ...member, grantId: accept.json().grantId };
    const reused = write(f.member, current, { ...range, operationId: payload.operationId });
    expect((await f.request(f.member, 'POST', base(s) + '/exports', reused)).statusCode).toBe(409);
    const events = (await f.request(f.member, 'GET', auditUrl(current))).json().items;
    expect(events.filter((event: { event: string }) => event.event === 'export')).toMatchObject([
      { operationId: payload.operationId, delivery: 'interrupted' },
      { operationId: completed.operationId, delivery: 'finished' },
    ]);
  } finally {
    await peer.close();
  }
});
