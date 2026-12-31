/**
 * Executable examples for docs/family-ledger.md. Only the TEMP grants, invites and
 * audit projection are proposals. Posting, balances and replay use the real services.
 * No family route, tenant switch or persistent schema is installed by these tests.
 */
import { randomUUID } from 'node:crypto';
import { readFileSync } from 'node:fs';
import Database from 'better-sqlite3';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { AccountBalanceService } from '../src/services/account-balance-service.js';
import {
  FinancialOperationMismatchError,
  getFinancialOperation,
  runFinancialOperation,
} from '../src/services/financial-operation-store.js';
import { TransactionService } from '../src/services/transaction-service.js';

const policy = readFileSync(new URL('./fixtures/family-space.sql', import.meta.url), 'utf8');
const now = Date.UTC(2026, 11, 15);
const editor = { spaceId: 'home', expectedUserId: 'writer', grantId: 'writer-1' };
const owner = { spaceId: 'home', expectedUserId: 'host', grantId: 'host-1' };
const viewer = { spaceId: 'home', expectedUserId: 'reader', grantId: 'reader-1' };
type Scope = typeof editor;
const opened: Db[] = [];
let db: Db;

function space(id: string): Db {
  const target = new Database(':memory:');
  opened.push(target);
  target.pragma('foreign_keys = ON');
  initializeDatabase(target, null);
  target.exec(policy);
  target.prepare("INSERT INTO space_meta VALUES (1, ?, 'active')").run(id);
  target.exec(`INSERT INTO space_members VALUES
    ('host', 'host-1', 'owner'), ('writer', 'writer-1', 'editor'), ('reader', 'reader-1', 'viewer')`);
  return target;
}

beforeEach(() => { db = space('home'); });
afterEach(() => { for (const target of opened.splice(0)) closeDatabase(target); });

function allowed(target: Db, actor: string, scope: Scope, action: string): boolean {
  return actor === scope.expectedUserId && target.prepare(`
    SELECT 1 FROM space_permissions
    WHERE space_id = ? AND user_id = ? AND grant_id = ? AND action = ?
  `).get(scope.spaceId, actor, scope.grantId, action) !== undefined;
}

// The operation is already bound to a request's ledger. The actor comes from the
// authenticated session, separately from the frozen client scope.
function post(target: Db, actor: string, scope: Scope, operationId: string, amountCents = 1234) {
  return target.transaction(() => {
    if (!allowed(target, actor, scope, 'create')) throw new Error('Access denied');
    const bill = {
      type: 0, accountId: 'builtin-default-account', categoryId: 'builtin-expense-food',
      amountCents, date: now, note: '示例支出',
    };
    return runFinancialOperation(target, {
      actorId: actor, operationId, now, method: 'POST',
      resource: `/api/v1/spaces/${scope.spaceId}/transactions`,
      canonicalPayload: { ...scope, ...bill },
    }, () => {
      const row = new TransactionService(target, { actorId: actor, now: () => now }).create(bill);
      target.prepare(`INSERT INTO space_audit(actor_id, grant_id, event, resource_id, operation_id)
        VALUES (?, ?, 'create', ?, ?)`).run(actor, scope.grantId, row.id, operationId);
      return { statusCode: 201, response: { ...scope, id: row.id } };
    }).response;
  }).immediate();
}

function receipt(target: Db, actor: string, scope: Scope, operationId: string) {
  return target.transaction(() => {
    if (!allowed(target, actor, scope, 'receipt')) return undefined;
    const grant = target.prepare(`SELECT 1 FROM space_audit
      WHERE operation_id = ? AND actor_id = ? AND grant_id = ?`).get(operationId, actor, scope.grantId);
    return grant && getFinancialOperation(target, operationId, actor)?.response;
  })();
}

function totals(target: Db) {
  const counts = target.prepare(`SELECT
    (SELECT count(*) FROM transactions) AS bills,
    (SELECT count(*) FROM financial_operations) AS receipts,
    (SELECT count(*) FROM space_audit WHERE event = 'create') AS writes`).get();
  return {
    balance: new AccountBalanceService(target).balances().totalBalanceCents,
    ...(counts as { bills: number; receipts: number; writes: number }),
  };
}

// The recipient can accept the offered role only. The invitation ID is a locator,
// not a registration code, a choice of role or permission to read any entries.
function accept(actor: string, spaceId: string, at: number) {
  return db.transaction(() => {
    const offer = db.prepare(`UPDATE space_invites SET state = 'accepted'
      WHERE id = 'offer' AND recipient_id = ? AND state = 'pending' AND expires_at > ?
        AND NOT EXISTS (SELECT 1 FROM space_members WHERE user_id = recipient_id)
        AND EXISTS (SELECT 1 FROM space_permissions
                    WHERE space_id = ? AND grant_id = issuer_grant_id AND action = 'manage')
      RETURNING role`).pluck().get(actor, at, spaceId);
    if (!offer) return undefined;
    const grantId = randomUUID();
    db.prepare('INSERT INTO space_members VALUES (?, ?, ?)').run(actor, grantId, offer);
    db.prepare(`INSERT INTO space_audit(actor_id, grant_id, event, resource_id)
      VALUES (?, ?, 'join', 'offer')`).run(actor, grantId);
    return { spaceId, expectedUserId: actor, grantId };
  }).immediate();
}

describe('P2-08 proposed targeted invitations', () => {
  beforeEach(() => {
    db.prepare(`INSERT INTO space_invites
      VALUES ('offer', 'host-1', 'guest', 'viewer', ?, 'pending')`).run(now + 1);
  });

  it('requires the named account and explicit acceptance, then grants the offered role once', () => {
    expect(accept('registration-admin', 'home', now)).toBeUndefined();
    expect(accept('guest', 'other', now)).toBeUndefined();
    expect(db.prepare("SELECT 1 FROM space_permissions WHERE user_id = 'guest'").get()).toBeUndefined();
    const joined = accept('guest', 'home', now)!;
    expect(allowed(db, 'guest', joined, 'read')).toBe(true);
    expect(allowed(db, 'guest', joined, 'create')).toBe(false);
    db.exec("DELETE FROM space_members WHERE user_id = 'guest'");
    expect(accept('guest', 'home', now)).toBeUndefined();
    expect(db.prepare('SELECT actor_id, event FROM space_audit').all()).toEqual([
      { actor_id: 'guest', event: 'join' },
    ]);
  });

  it.each([
    ['expired at the cutoff', 'UPDATE space_invites SET expires_at = expires_at - 1'],
    ['withdrawn', "UPDATE space_invites SET state = 'revoked'"],
    ['declined', "UPDATE space_invites SET state = 'declined'"],
    ['issuer grant replaced', "UPDATE space_members SET grant_id = 'host-2' WHERE role = 'owner'"],
    ['frozen during restore', "UPDATE space_meta SET state = 'frozen'"],
  ])('rejects an inactive offer (%s)', (_, change) => {
    db.exec(change);
    expect(accept('guest', 'home', now)).toBeUndefined();
    expect(db.prepare("SELECT 1 FROM space_members WHERE user_id = 'guest'").get()).toBeUndefined();
    expect(db.prepare('SELECT count(*) FROM space_audit').pluck().get()).toBe(0);
  });
});

describe('P2-08 proposed space grants', () => {
  it.each([
    [owner, ['audit', 'correct', 'create', 'export', 'manage', 'read', 'receipt']],
    [editor, ['create', 'leave', 'read', 'receipt']],
    [viewer, ['leave', 'read']],
    [{ ...owner, expectedUserId: 'registration-admin' }, []],
  ] as const)('limits %o to explicitly granted actions', (scope, actions) => {
    const granted = db.prepare(`SELECT action FROM space_permissions
      WHERE user_id = ? AND grant_id = ? ORDER BY action`).pluck().all(scope.expectedUserId, scope.grantId);
    expect(granted).toEqual(actions);
  });

  it('rejects a read-only write or mismatched actor, space or grant without changing money', () => {
    for (const [actor, scope] of [
      ['reader', viewer], ['reader', editor], ['writer', { ...editor, grantId: owner.grantId }],
      ['writer', { ...editor, spaceId: 'other' }],
    ] as const) {
      expect(() => post(db, actor, scope, randomUUID())).toThrow('Access denied');
    }
    expect(totals(db)).toEqual({ balance: 0, bills: 0, receipts: 0, writes: 0 });
  });

  it('isolates identical built-in account IDs and operation IDs across spaces and actors', () => {
    const other = space('other');
    const operationId = randomUUID();
    const original = post(db, 'writer', editor, operationId);
    const otherScope = { ...editor, spaceId: 'other' };
    const second = post(other, 'writer', otherScope, operationId, 99);
    expect(second.id).not.toBe(original.id);
    expect(receipt(other, 'writer', otherScope, operationId)).toEqual(second);
    expect(receipt(db, 'writer', editor, operationId)).toEqual(original);
    expect(receipt(db, 'host', owner, operationId)).toBeUndefined();
    expect(() => post(db, 'host', owner, operationId)).toThrow(FinancialOperationMismatchError);
    expect(totals(db)).toEqual({ balance: -1234, bills: 1, receipts: 1, writes: 1 });
    expect(totals(other)).toEqual({ balance: -99, bills: 1, receipts: 1, writes: 1 });
  });

  it('rechecks membership before replay, but checks live references only on first commit', () => {
    const operationId = randomUUID();
    const original = post(db, 'writer', editor, operationId);
    db.exec('UPDATE accounts SET disabled = 1');
    expect(post(db, 'writer', editor, operationId)).toEqual(original);
    expect(() => post(db, 'writer', editor, operationId, 99)).toThrow(FinancialOperationMismatchError);
    db.exec("UPDATE space_members SET role = 'viewer', grant_id = 'writer-2' WHERE user_id = 'writer'");
    expect(() => post(db, 'writer', editor, operationId)).toThrow('Access denied');
    expect(receipt(db, 'writer', editor, operationId)).toBeUndefined();
    const reader = { ...editor, grantId: 'writer-2' };
    expect(allowed(db, 'writer', reader, 'read')).toBe(true);
    expect(receipt(db, 'writer', reader, operationId)).toBeUndefined();
    expect(totals(db)).toEqual({ balance: -1234, bills: 1, receipts: 1, writes: 1 });
  });

  it('blocks a queued write after removal and after rejoining with the same role', () => {
    const committed = randomUUID();
    post(db, 'writer', editor, committed);
    const pending = randomUUID();
    const resume = () => post(db, 'writer', editor, pending);
    db.exec("DELETE FROM space_members WHERE user_id = 'writer'");
    expect(resume).toThrow('Access denied');
    expect(allowed(db, 'writer', editor, 'read')).toBe(false);
    expect(receipt(db, 'writer', editor, committed)).toBeUndefined();
    db.exec("INSERT INTO space_members VALUES ('writer', 'writer-2', 'editor')");
    const fresh = { ...editor, grantId: 'writer-2' };
    expect(allowed(db, 'writer', fresh, 'create')).toBe(true);
    expect(resume).toThrow('Access denied');
    expect(receipt(db, 'writer', fresh, committed)).toBeUndefined();
    expect(() => post(db, 'writer', fresh, committed)).toThrow(FinancialOperationMismatchError);
    expect(totals(db)).toEqual({ balance: -1234, bills: 1, receipts: 1, writes: 1 });
  });

  it.each(['frozen', 'archived'])('stops even the owner when the space is %s', state => {
    const operationId = randomUUID();
    post(db, 'host', owner, operationId);
    db.prepare('UPDATE space_meta SET state = ?').run(state);
    expect(db.prepare('SELECT count(*) FROM space_permissions').pluck().get()).toBe(0);
    expect(receipt(db, 'host', owner, operationId)).toBeUndefined();
    expect(() => post(db, 'host', owner, operationId)).toThrow('Access denied');
  });

  it('rolls back the bill and receipt when the audit event cannot be appended', () => {
    db.exec(`CREATE TEMP TRIGGER reject_event BEFORE INSERT ON space_audit
      BEGIN SELECT RAISE(ABORT, 'audit unavailable'); END`);
    const operationId = randomUUID();
    expect(() => post(db, 'writer', editor, operationId)).toThrow('audit unavailable');
    expect(totals(db)).toEqual({ balance: 0, bills: 0, receipts: 0, writes: 0 });
    db.exec('DROP TRIGGER reject_event');
    post(db, 'writer', editor, operationId);
    expect(totals(db)).toEqual({ balance: -1234, bills: 1, receipts: 1, writes: 1 });
  });
});
