import { randomUUID } from 'node:crypto';
import { describe, expect, it } from 'vitest';
import type { Db } from '../src/db/index.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { useFamilySpace, write } from './helpers/family-space.js';

const f = useFamilySpace();
const expense = () => ({
  type: 0,
  accountId: 'builtin-default-account',
  categoryId: 'builtin-expense-food',
  amountCents: 1234,
  date: f.now,
  note: '家庭晚餐',
});
const income = () => ({
  ...expense(),
  type: 1,
  categoryId: 'builtin-income-other',
  amountCents: 5000,
});
type Grant = { spaceId: string; grantId: string };
const url = (s: Grant, path = 'transactions') => `/api/v1/spaces/${s.spaceId}/${path}`;
const read = (s: Grant, path = 'transactions') => `${url(s, path)}?grantId=${s.grantId}`;

function inspect<T>(s: Grant, fn: (db: Db) => T): T {
  const db = f.identity.spaces.openActiveLedger(s.spaceId);
  try {
    return fn(db);
  } finally {
    db.close();
  }
}

function counts(s: Grant) {
  return inspect(s, (db) =>
    db
      .prepare(
        `SELECT
    (SELECT COUNT(*) FROM transactions) AS bills,
    (SELECT COUNT(*) FROM financial_operations) AS receipts,
    (SELECT COUNT(*) FROM space_audit WHERE event LIKE 'transaction-%') AS entries`,
      )
      .get(),
  );
}

describe('shared online bills', () => {
  it('binds balances and transaction pages to the same revision when another member posts', async () => {
    const owner = await f.create();
    const editor = await f.join(owner);
    const before = (await f.request(f.owner, 'GET', read(owner, 'accounts'))).json();
    expect(before.totalBalanceCents).toBe(0);
    expect(before.revision).toEqual(expect.any(String));
    expect((await f.request(f.owner, 'GET', read(owner))).json().revision).toBe(before.revision);

    const body = write(f.member, editor, expense());
    const response = await f.request(f.member, 'POST', url(editor), body);
    expect(response.statusCode).toBe(201);
    const page = (await f.request(f.owner, 'GET', read(owner))).json();
    expect(page.revision).not.toBe(before.revision);
    expect(page.summary.surplusCents).toBe(-1234);
    // A replay and a membership change must not invalidate the financial snapshot.
    expect((await f.request(f.member, 'POST', url(editor), body)).statusCode).toBe(201);
    await f.join(owner, f.other, 'viewer');
    const after = (await f.request(f.owner, 'GET', read(owner, 'accounts'))).json();
    expect(after).toMatchObject({ revision: page.revision, totalBalanceCents: -1234 });
    expect((await f.request(f.member, 'GET', read(editor))).json().revision).not.toBe(
      page.revision,
    );
  });

  it('isolates two spaces and the private ledger, even with identical operation IDs', async () => {
    const owner = await f.create();
    const editor = await f.join(owner);
    const viewer = await f.join(owner, f.other, 'viewer');
    const second = await f.create(f.owner, '另一本');
    const request = write(f.member, editor, expense());
    const result = await f.request(f.member, 'POST', url(editor), request);
    expect(result.statusCode).toBe(201);
    expect(result.json()).toMatchObject({
      ...expense(),
      userId: f.member.userId,
      grantId: editor.grantId,
    });
    expect((await f.request(f.member, 'POST', url(editor), request)).json()).toEqual(result.json());
    const otherRequest = write(f.owner, second, { ...income(), operationId: request.operationId });
    expect((await f.request(f.owner, 'POST', url(second), otherRequest)).statusCode).toBe(201);
    expect(counts(owner)).toEqual({ bills: 1, receipts: 1, entries: 1 });
    expect(counts(second)).toEqual({ bills: 1, receipts: 1, entries: 1 });
    const bills = (await f.request(f.other, 'GET', read(viewer))).json();
    expect(bills).toMatchObject({
      userId: f.other.userId,
      spaceId: owner.spaceId,
      items: [{ ...expense(), id: result.json().id }],
      total: 1,
      summary: { incomeCents: 0, expenseCents: 1234, surplusCents: -1234 },
    });
    expect(bills.items[0]).not.toHaveProperty('userId');
    expect(bills.items[0]).not.toHaveProperty('fundPurpose');
    const accounts = (await f.request(f.other, 'GET', read(viewer, 'accounts'))).json();
    expect(accounts.totalBalanceCents).toBe(-1234);
    expect(accounts.items).toContainEqual(
      expect.objectContaining({ id: expense().accountId, balanceCents: -1234 }),
    );
    expect(
      (await f.request(f.owner, 'GET', read(second, 'accounts'))).json().totalBalanceCents,
    ).toBe(5000);
    for (const user of [f.owner, f.member, f.other]) {
      expect(
        (await f.request(user, 'GET', '/api/v1/accounts/balances')).json().totalBalanceCents,
      ).toBe(0);
      expect(
        (
          await f.request(
            user,
            'GET',
            `/api/v1/financial-planning/operations/${request.operationId}`,
          )
        ).statusCode,
      ).toBe(404);
    }
    const op = `operations/${request.operationId}`;
    expect((await f.request(f.member, 'GET', read(editor, op))).json()).toMatchObject({
      userId: f.member.userId,
      grantId: editor.grantId,
      spaceId: editor.spaceId,
      resource: url(editor),
      method: 'POST',
      statusCode: 201,
      response: result.json(),
    });
    expect((await f.request(f.owner, 'GET', read(owner, op))).statusCode).toBe(404);
    expect((await f.request(f.other, 'GET', read(viewer, op))).statusCode).toBe(403);
    expect(
      (await f.request(f.other, 'POST', url(viewer), write(f.other, viewer, expense()))).statusCode,
    ).toBe(403);
    for (const [actor, grant, fields] of [
      [f.member, editor, income()],
      [f.owner, owner, expense()],
    ] as const) {
      const reuse = write(actor, grant, { ...fields, operationId: request.operationId });
      expect((await f.request(actor, 'POST', url(grant), reuse)).statusCode).toBe(409);
    }
  });

  it('preserves original receipts after owner corrections and soft deletion at the same clock tick', async () => {
    const owner = await f.create();
    const editor = await f.join(owner);
    const request = write(f.member, editor, expense());
    const first = (await f.request(f.member, 'POST', url(editor), request)).json();
    const path = url(owner, `transactions/${first.id}`);
    const original = { transactionId: first.id, expectedUpdatedAt: first.updatedAt };
    for (const method of ['PATCH', 'DELETE'] as const) {
      const fields = method === 'PATCH' ? { ...original, ...income() } : original;
      expect(
        (await f.request(f.member, method, path, write(f.member, editor, fields))).statusCode,
      ).toBe(403);
      const wrongId = write(f.owner, owner, { ...fields, transactionId: randomUUID() });
      expect((await f.request(f.owner, method, path, wrongId)).statusCode).toBe(400);
    }
    const patch = write(f.owner, owner, { ...original, ...income() });
    const corrected = await f.request(f.owner, 'PATCH', path, patch);
    expect(corrected.statusCode).toBe(200);
    expect(corrected.json()).toMatchObject({
      ...income(),
      id: first.id,
      updatedAt: first.updatedAt + 1,
    });
    expect(
      (await f.request(f.owner, 'GET', read(owner, 'accounts'))).json().totalBalanceCents,
    ).toBe(5000);
    expect(
      (await f.request(f.owner, 'PATCH', path, { ...patch, operationId: randomUUID() })).statusCode,
    ).toBe(409);
    expect(
      (await f.request(f.owner, 'DELETE', path, write(f.owner, owner, original))).statusCode,
    ).toBe(409);
    const remove = write(f.owner, owner, {
      ...original,
      expectedUpdatedAt: corrected.json().updatedAt,
    });
    const deleted = await f.request(f.owner, 'DELETE', path, remove);
    expect(deleted.statusCode).toBe(200);
    expect(deleted.json()).toMatchObject({ id: first.id, deleted: true });
    expect((await f.request(f.owner, 'DELETE', path, remove)).json()).toEqual(deleted.json());
    expect((await f.request(f.owner, 'PATCH', path, patch)).json()).toEqual(corrected.json());
    expect((await f.request(f.member, 'POST', url(editor), request)).json()).toEqual(first);
    expect((await f.request(f.member, 'GET', read(editor))).json()).toMatchObject({
      total: 0,
      items: [],
    });
    expect(
      (await f.request(f.member, 'GET', read(editor, 'accounts'))).json().totalBalanceCents,
    ).toBe(0);
    expect(counts(owner)).toEqual({ bills: 1, receipts: 3, entries: 3 });
    expect(
      inspect(owner, (db) => db.prepare('SELECT deleted, amount_cents FROM transactions').get()),
    ).toEqual({ deleted: 1, amount_cents: 5000 });
  });

  it('requires an exact ordinary bill, a usable local account and a leaf category', async () => {
    const s = await f.create();
    inspect(s, (db) =>
      db.exec(`INSERT INTO categories
      (id, name, type, icon, color, updated_at, parent_id) VALUES
      ('child', '午餐', 0, 'food', 0, 1, 'builtin-expense-food'),
      ('renamed', ' 工资 ', 1, 'salary', 0, 1, NULL);
      INSERT INTO accounts(id, name, type, disabled, updated_at) VALUES ('off', '已停用', 0, 1, 1)`),
    );
    f.db.exec(`INSERT INTO accounts(id, name, type, updated_at) VALUES ('private', '私账', 0, 1)`);
    const options = await f.request(f.owner, 'GET', read(s, 'categories'));
    expect(options.statusCode).toBe(200);
    const ids = options.json<{ items: { id: string }[] }>().items.map((item) => item.id);
    expect(ids).toContain('child');
    expect(ids).toContain('builtin-income-other');
    for (const id of [
      'builtin-expense-food',
      'builtin-income-salary',
      'renamed',
      'builtin-income-refund',
    ]) {
      expect(ids).not.toContain(id);
    }
    const request = write(f.owner, s, { ...expense(), categoryId: 'child' });
    for (const change of [
      { type: 1 },
      { type: 2 },
      { type: false },
      { amountCents: Number.MAX_SAFE_INTEGER + 1 },
      { amountCents: 0 },
      { amountCents: 1.5 },
      { date: f.now + 0.5 },
      { date: f.now + 86_400_001 },
      { accountId: 'private' },
      { accountId: 'off' },
      { accountId: ' ' + expense().accountId },
      { categoryId: 'builtin-expense-food' },
      { ...income(), categoryId: 'builtin-income-refund' },
      { ...income(), categoryId: 'builtin-income-salary' },
      { ...income(), categoryId: 'renamed' },
      { isRefund: false },
      { tags: [] },
      { fundPurpose: null },
      { note: null },
      { note: undefined },
    ]) {
      const res = await f.request(f.owner, 'POST', url(s), { ...request, ...change });
      expect(res.statusCode, JSON.stringify(change)).toBe(400);
    }
    expect(counts(s)).toEqual({ bills: 0, receipts: 0, entries: 0 });
    const posted = await f.request(f.owner, 'POST', url(s), request);
    expect(posted.statusCode).toBe(201);
    const edit = write(f.owner, s, {
      ...request,
      transactionId: posted.json().id,
      operationId: randomUUID(),
      expectedUpdatedAt: posted.json().updatedAt,
    });
    const path = url(s, 'transactions/' + posted.json().id);
    expect(
      (await f.request(f.owner, 'PATCH', path, { ...edit, amountCents: undefined })).statusCode,
    ).toBe(400);
    inspect(s, (db) =>
      db.prepare('UPDATE accounts SET disabled = 1 WHERE id = ?').run(expense().accountId),
    );
    expect((await f.request(f.owner, 'PATCH', path, edit)).statusCode).toBe(400);
    expect((await f.request(f.owner, 'POST', url(s), request)).json()).toEqual(posted.json());
    expect(counts(s)).toEqual({ bills: 1, receipts: 1, entries: 1 });
  });

  it('paginates in stable order and binds the cursor to grant, range and all bill changes', async () => {
    const owner = await f.create();
    const viewer = await f.join(owner, f.member, 'viewer');
    const ids = inspect(owner, (db) => {
      const writer = new TransactionService(db, { actorId: f.owner.userId, now: () => f.now });
      const result = Array.from({ length: 51 }, () => writer.create(expense()).id);
      writer.create({ ...income(), date: f.now - 1 });
      writer.create({ ...income(), date: f.now + 1 });
      writer.create({ ...income(), categoryId: 'builtin-income-salary' });
      writer.create({ ...income(), isRefund: true, categoryId: 'builtin-income-refund' });
      return result.sort();
    });
    const range = `&from=${f.now}&to=${f.now + 1}`;
    const page = (await f.request(f.owner, 'GET', read(owner) + range)).json();
    expect(page).toMatchObject({
      total: 51,
      limit: 50,
      nextCursor: expect.any(String),
      summary: { expenseCents: 51 * 1234, incomeCents: 0, surplusCents: -51 * 1234 },
    });
    expect(page.items.map((item: { id: string }) => item.id)).toEqual(ids.slice(0, 50));
    const cursor = '&cursor=' + encodeURIComponent(page.nextCursor);
    const next = (await f.request(f.owner, 'GET', read(owner) + range + cursor)).json();
    expect(next).toMatchObject({
      items: [{ id: ids[50] }],
      total: 51,
      nextCursor: null,
      summary: page.summary,
    });
    const all = (await f.request(f.owner, 'GET', read(owner))).json();
    expect(all).toMatchObject({ total: 53, summary: { incomeCents: 10000 } });
    for (const query of [
      '&limit=1',
      '&from=1',
      '&to=2',
      '&from=1&to=1',
      '&from=0&from=1&to=2',
      '&from=1.5&to=2',
    ]) {
      expect((await f.request(f.owner, 'GET', read(owner) + query)).statusCode).toBe(400);
    }
    expect((await f.request(f.owner, 'GET', read(owner) + cursor)).statusCode).toBe(409);
    expect((await f.request(f.member, 'GET', read(viewer) + range + cursor)).statusCode).toBe(409);
    const edit = write(f.owner, owner, {
      ...expense(),
      transactionId: ids[50],
      expectedUpdatedAt: f.now,
      note: '更正',
    });
    expect(
      (await f.request(f.owner, 'PATCH', url(owner, 'transactions/' + ids[50]), edit)).statusCode,
    ).toBe(200);
    expect((await f.request(f.owner, 'GET', read(owner) + range + cursor)).statusCode).toBe(409);
  });

  it('never replays old receipts after removal and rejoining under the same role', async () => {
    const owner = await f.create();
    const editor = await f.join(owner);
    const billed = write(f.member, editor, expense());
    const op = 'operations/' + billed.operationId;
    expect((await f.request(f.member, 'POST', url(editor), billed)).statusCode).toBe(201);
    const removal = write(f.owner, owner, {
      memberId: f.member.userId,
      targetGrantId: editor.grantId,
      action: 'remove',
    });
    const remove = await f.request(
      f.owner,
      'POST',
      url(owner, 'members/' + f.member.userId + '/actions'),
      removal,
    );
    expect(remove.statusCode).toBe(200);
    expect((await f.request(f.member, 'GET', read(editor, op))).statusCode).toBe(404);
    expect((await f.request(f.member, 'POST', url(editor), billed)).statusCode).toBe(404);
    const current = await f.join(owner);
    expect(current.grantId).not.toBe(editor.grantId);
    expect((await f.request(f.member, 'POST', url(editor), billed)).statusCode).toBe(409);
    expect((await f.request(f.member, 'GET', read(editor, op))).statusCode).toBe(409);
    expect((await f.request(f.member, 'GET', read(current, op))).statusCode).toBe(404);
    const changed = { ...billed, grantId: current.grantId };
    expect((await f.request(f.member, 'POST', url(current), changed)).statusCode).toBe(409);
    expect((await f.request(f.member, 'GET', read(current))).json()).toMatchObject({
      items: [expense()],
    });
    expect(counts(owner)).toEqual({ bills: 1, receipts: 1, entries: 1 });
  });

  it('rolls back the bill and audit on either insert failure and reserves non-financial IDs', async () => {
    const owner = await f.create();
    const created = inspect(owner, (db) =>
      db.prepare('SELECT operation_id FROM space_audit WHERE seq = 1').pluck().get(),
    );
    const body = write(f.owner, owner, expense());
    expect(
      (await f.request(f.owner, 'POST', url(owner), { ...body, operationId: created })).statusCode,
    ).toBe(409);
    for (const table of ['space_audit', 'financial_operations']) {
      inspect(owner, (db) =>
        db.exec(`CREATE TRIGGER fail_insert BEFORE INSERT ON ${table}
        BEGIN SELECT RAISE(ABORT, 'injected storage failure'); END`),
      );
      const result = await f.request(f.owner, 'POST', url(owner), body);
      expect(result.statusCode).toBe(503);
      expect(result.body).not.toContain('injected storage failure');
      expect(counts(owner)).toEqual({ bills: 0, receipts: 0, entries: 0 });
      expect(
        (await f.request(f.owner, 'GET', read(owner, 'accounts'))).json().totalBalanceCents,
      ).toBe(0);
      inspect(owner, (db) => db.exec('DROP TRIGGER fail_insert'));
    }
    expect((await f.request(f.owner, 'POST', url(owner), body)).statusCode).toBe(201);
    const tooMuch = write(f.owner, owner, { ...expense(), amountCents: Number.MAX_SAFE_INTEGER });
    expect((await f.request(f.owner, 'POST', url(owner), tooMuch)).statusCode).toBe(400);
    expect(counts(owner)).toEqual({ bills: 1, receipts: 1, entries: 1 });
  });
});
