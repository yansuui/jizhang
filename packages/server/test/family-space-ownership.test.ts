import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { createSystemBackup, restoreSystemBackup } from '../src/cli-system.js';
import type { Db } from '../src/db/index.js';
import { spaceFile } from '../src/spaces/ledger.js';
import {
  useFamilySpace,
  write,
  type FamilyGrant,
  type FamilyUser,
} from './helpers/family-space.js';
import {
  confirm,
  initializeAuthority,
  reserve,
  review,
  type Change,
  type Owner,
  type ReviewScope,
} from './helpers/ownership-review.js';

// Independent of the source, bundle and all restore targets. Only this fixture
// knows the installation and the current recovery job. No production hook.
const installationId = randomUUID();
let root: string;
let db: Db;
let revision: number;
beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'jizhang-authority-'));
  db = new Database(join(root, 'authority.db'));
  initializeAuthority(db, installationId);
  revision = 0;
});
afterEach(() => {
  db.close();
  rmSync(root, { recursive: true, force: true });
});

function record(change: Change) {
  const operation = reserve(db, installationId, revision, change.kind);
  revision = confirm(db, operation, change);
  return operation;
}

function scope(spaceId: string, userId: string, restoreId: string): ReviewScope {
  return { installationId, revision, spaceId, userId, restoreId };
}

describe('C2 independent ownership history (test model)', () => {
  const spaceId = randomUUID();
  const owner = { userId: randomUUID(), grantId: randomUUID() };
  let original: ReviewScope;
  beforeEach(() => {
    record({ kind: 'enable', userId: owner.userId });
    record({ kind: 'create', spaceId, owner });
    original = scope(spaceId, owner.userId, record({ kind: 'restore' }));
  });

  it('requires a live, complete history for this installation, attempt, space and account', () => {
    expect(review(db, original, owner)).toBe('verify-identity');
    expect(review(null, original, owner)).toBe('blocked');
    expect(review(db, original, null)).toBe('blocked');
    for (const field of ['installationId', 'restoreId', 'spaceId', 'userId']) {
      expect(review(db, { ...original, [field]: randomUUID() }, owner)).toBe('blocked');
    }
    expect(review(db, original, { ...owner, grantId: randomUUID() })).toBe('blocked');
  });

  it.each([1, 2, 3])('rejects an incomplete history missing revision %i', (missing) => {
    db.prepare('DELETE FROM history WHERE revision = ?').run(missing);
    expect(review(db, original, owner)).toBe('blocked');
  });

  it('rejects a stale revision or truncated tail even when the owner has not changed', () => {
    record({ kind: 'enable', userId: randomUUID() });
    const refreshed = { ...original, revision };
    expect(review(db, original, owner)).toBe('blocked');
    expect(review(db, refreshed, owner)).toBe('verify-identity');
    db.prepare('DELETE FROM history WHERE revision = ?').run(revision);
    expect(review(db, refreshed, owner)).toBe('blocked');
  });

  it('retains an unfinished change across a failed audit, restart and competing writer', () => {
    const concurrent = new Database(join(root, 'authority.db'), { fileMustExist: true });
    try {
      const op = reserve(concurrent, installationId, revision, 'revoke');
      expect(review(db, original, owner)).toBe('blocked');
      expect(() => reserve(db, installationId, revision, 'restore')).toThrow('Stale or busy');
      const revoked = { kind: 'revoke', spaceId, previous: owner } as const;
      expect(() => confirm(db, randomUUID(), revoked)).toThrow('Unmatched');
      expect(() => confirm(db, op, { kind: 'restore' })).toThrow('Unmatched');
      db.exec(`CREATE TEMP TRIGGER stop_audit BEFORE INSERT ON history
        BEGIN SELECT RAISE(ABORT, 'stop audit'); END`);
      expect(() => confirm(db, op, revoked)).toThrow('stop audit');
      db.close();
      db = new Database(join(root, 'authority.db'), { fileMustExist: true });
      expect(review(db, original, owner)).toBe('blocked');
      revision = confirm(db, op, revoked);
      expect(() => confirm(concurrent, op, revoked)).toThrow('Unmatched');
      expect(() => reserve(concurrent, installationId, original.revision, 'restore')).toThrow(
        'Stale or busy',
      );
      expect(review(db, original, owner)).toBe('blocked');
      expect(review(db, { ...original, revision }, owner)).toBe('blocked');
    } finally {
      concurrent.close();
    }
  });

  it('rejects conflicting transfer ancestry even if the last owner looks correct', () => {
    const other = { userId: randomUUID(), grantId: randomUUID() };
    record({ kind: 'enable', userId: other.userId });
    record({
      kind: 'transfer',
      spaceId,
      previous: { ...owner, grantId: randomUUID() },
      owner: other,
    });
    expect(review(db, { ...original, userId: other.userId, revision }, other)).toBe('blocked');
  });

  it('does not accept a reused owner grant when ownership returns to the original account', () => {
    const other = { userId: randomUUID(), grantId: randomUUID() };
    record({ kind: 'enable', userId: other.userId });
    record({ kind: 'transfer', spaceId, previous: owner, owner: other });
    record({ kind: 'transfer', spaceId, previous: other, owner });
    expect(review(db, { ...original, revision }, owner)).toBe('blocked');
  });
});

describe('C2 review against real frozen backups', () => {
  const f = useFamilySpace();
  const base = '/api/v1/spaces';

  async function create() {
    record({ kind: 'enable', userId: f.owner.userId });
    const operationId = reserve(db, installationId, revision, 'create');
    const response = await f.request(f.owner, 'POST', base, {
      expectedUserId: f.owner.userId,
      operationId,
      name: '家庭',
    });
    expect(response.statusCode).toBe(201);
    const space = response.json<FamilyGrant>();
    const owner = { userId: f.owner.userId, grantId: space.grantId };
    revision = confirm(db, operationId, { kind: 'create', spaceId: space.spaceId, owner });
    return { space, owner };
  }

  async function transfer(
    spaceId: string,
    from: FamilyUser,
    to: FamilyUser,
    interruptIndex = false,
  ) {
    const current = async (user: FamilyUser) => {
      const result = await f.request(user, 'GET', base);
      expect(result.statusCode).toBe(200);
      const [grant] = result.json<{ spaces: FamilyGrant[] }>().spaces;
      if (grant?.spaceId !== spaceId) throw new Error('Unexpected fixture space');
      return grant;
    };
    const source = await current(from);
    const target = await current(to);
    const url = base + '/' + spaceId;
    const offer = await f.request(
      from,
      'POST',
      url + '/members/' + to.userId + '/actions',
      write(from, source, {
        action: 'transfer',
        memberId: to.userId,
        targetGrantId: target.grantId,
      }),
    );
    expect(offer.statusCode).toBe(200);
    const operationId = reserve(db, installationId, revision, 'transfer');
    const { transferId } = offer.json<{ transferId: string }>();
    if (interruptIndex) {
      f.identity.db.exec(`CREATE TEMP TRIGGER stop_publish BEFORE INSERT ON space_candidates
        BEGIN SELECT RAISE(ABORT, 'stop index'); END`);
    }
    const indexed = f.identity.spaces.record(spaceId).indexed_revision;
    const accepted = await f.request(
      to,
      'POST',
      url + '/actions',
      write(to, target, { action: 'accept-transfer', transferId, operationId }),
    );
    expect(accepted.statusCode).toBe(interruptIndex ? 503 : 200);
    if (interruptIndex) {
      expect(f.identity.spaces.record(spaceId).indexed_revision).toBe(indexed);
      expect(() => reserve(db, installationId, revision, 'restore')).toThrow('Stale or busy');
      f.identity.db.exec('DROP TRIGGER stop_publish');
      f.identity.spaces.recover();
      expect(f.identity.spaces.record(spaceId).indexed_revision).toBeGreaterThan(indexed);
    }
    // The audit identifies the accepting member's OLD grant. Reconcile the
    // operation result with the current owner under the same ledger snapshot.
    const owner = { userId: to.userId, grantId: (await current(to)).grantId };
    const ledger = new Database(join(f.config.dataDir, spaceFile(spaceId)), { readonly: true });
    try {
      const decision = ledger
        .prepare(
          `SELECT a.actor_id, a.grant_id, a.resource_id, m.grant_id AS successor
         FROM space_audit a JOIN space_operations o USING(operation_id)
         JOIN space_members m ON m.user_id = a.actor_id AND m.role = 'owner'
           AND m.grant_id = json_extract(o.result_json, '$.grantId')
         WHERE a.event = 'accept-transfer' AND a.operation_id = ?`,
        )
        .all(operationId);
      expect(decision).toEqual([
        {
          actor_id: to.userId,
          grant_id: target.grantId,
          resource_id: transferId,
          successor: owner.grantId,
        },
      ]);
      expect(owner.grantId).not.toBe(target.grantId);
    } finally {
      ledger.close();
    }
    const previous = { userId: from.userId, grantId: source.grantId };
    revision = confirm(db, operationId, { kind: 'transfer', spaceId, previous, owner });
    return owner;
  }

  function restore(bundle: string, spaceId: string, userId: string) {
    const restoreId = reserve(db, installationId, revision, 'restore');
    const target = join(f.root, restoreId);
    restoreSystemBackup(bundle, target);
    const ledger = new Database(join(target, spaceFile(spaceId)), { readonly: true });
    let historical: Owner | null = null;
    try {
      expect(ledger.prepare('SELECT space_id, state FROM space_meta').get()).toEqual({
        space_id: spaceId,
        state: 'frozen',
      });
      expect(ledger.prepare('SELECT 1 FROM space_members').all()).toEqual([]);
      // A backup of an already frozen copy contains an earlier restore-revoke.
      // Only the current restore's revocations may be compared.
      const [marker, prior] = ledger
        .prepare(
          `SELECT event, resource_id, grant_id FROM space_audit
         WHERE event = 'restored' OR (event = 'restore-revoke' AND role = 'owner')
         ORDER BY seq DESC LIMIT 2`,
        )
        .all() as { event: string; resource_id: string; grant_id: string | null }[];
      expect(marker).toMatchObject({ event: 'restored', resource_id: spaceId });
      if (prior?.event === 'restore-revoke' && prior.grant_id) {
        historical = { userId: prior.resource_id, grantId: prior.grant_id };
      }
    } finally {
      ledger.close();
    }
    const identity = new Database(join(target, 'auth.db'), { readonly: true });
    try {
      expect(identity.prepare('SELECT 1 FROM space_candidates').all()).toEqual([]);
      expect(identity.prepare('SELECT 1 FROM sessions').all()).toEqual([]);
      if (
        identity.prepare('SELECT status FROM users WHERE id = ?').pluck().get(userId) !== 'active'
      )
        historical = null;
    } finally {
      identity.close();
    }
    revision = confirm(db, restoreId, { kind: 'restore' });
    return { request: scope(spaceId, userId, restoreId), historical, target };
  }

  it('reconciles a committed transfer after a failed index update without replaying it', async () => {
    const { space } = await create();
    record({ kind: 'enable', userId: f.member.userId });
    await f.join(space);
    const before = createSystemBackup(f.config.dataDir, f.root);
    const successor = await transfer(space.spaceId, f.owner, f.member, true);
    const after = createSystemBackup(f.config.dataDir, f.root);
    const previous = restore(before, space.spaceId, f.owner.userId);
    expect(review(db, previous.request, previous.historical)).toBe('blocked');
    const latest = restore(after, space.spaceId, successor.userId);
    expect(latest.historical).toEqual(successor);
    expect(review(db, latest.request, latest.historical)).toBe('verify-identity');
  });

  it('distinguishes A → B → A by grant and invalidates the first review on repeated restore', async () => {
    const { space, owner } = await create();
    const { spaceId } = space;
    record({ kind: 'enable', userId: f.member.userId });
    await f.join(space);
    const before = createSystemBackup(f.config.dataDir, f.root);
    const middle = await transfer(spaceId, f.owner, f.member);
    const during = createSystemBackup(f.config.dataDir, f.root);
    const latest = await transfer(spaceId, f.member, f.owner);
    const after = createSystemBackup(f.config.dataDir, f.root);
    expect(latest.userId).toBe(owner.userId);
    expect(latest.grantId).not.toBe(owner.grantId);
    for (const [bundle, expected] of [
      [before, owner],
      [during, middle],
    ] as const) {
      const { request, historical } = restore(bundle, spaceId, expected.userId);
      expect(historical).toEqual(expected);
      expect(review(db, request, historical)).toBe('blocked');
    }
    const first = restore(after, spaceId, latest.userId);
    expect(first.historical).toEqual(latest);
    expect(review(db, first.request, first.historical)).toBe('verify-identity');
    const second = restore(after, spaceId, latest.userId);
    expect(second.historical).toEqual(first.historical);
    expect(review(db, first.request, first.historical)).toBe('blocked');
    expect(review(db, { ...first.request, revision }, first.historical)).toBe('blocked');
    expect(review(db, second.request, second.historical)).toBe('verify-identity');
  });

  it('never treats a previous restoration audit as a grant revoked by this restore', async () => {
    const { space, owner } = await create();
    const active = createSystemBackup(f.config.dataDir, f.root);
    const first = restore(active, space.spaceId, owner.userId);
    expect(review(db, first.request, first.historical)).toBe('verify-identity');
    const frozen = createSystemBackup(first.target, f.root);
    const second = restore(frozen, space.spaceId, owner.userId);
    expect(second.historical).toBeNull();
    expect(review(db, second.request, second.historical)).toBe('blocked');
    expect(review(db, first.request, first.historical)).toBe('blocked');
  });

  it.each(['disable', 're-enable', 'archive'])(
    'keeps an older active snapshot blocked after %s',
    async (action) => {
      const { space, owner } = await create();
      const { spaceId } = space;
      const bundle = createSystemBackup(f.config.dataDir, f.root);
      const operationId = reserve(
        db,
        installationId,
        revision,
        action === 'archive' ? 'archive' : 'disable',
      );
      if (action === 'archive') {
        const archived = await f.request(
          f.owner,
          'POST',
          base + '/' + spaceId + '/actions',
          write(f.owner, space, { action: 'archive', confirm: true, operationId }),
        );
        expect(archived.statusCode).toBe(200);
        revision = confirm(db, operationId, { kind: 'archive', spaceId, previous: owner });
      } else {
        const update = f.identity.db.prepare('UPDATE users SET status = ? WHERE id = ?');
        update.run('disabled', owner.userId);
        f.identity.spaces.finishRevocations();
        revision = confirm(db, operationId, { kind: 'disable', userId: owner.userId });
        if (action === 're-enable') {
          const enable = reserve(db, installationId, revision, 'enable');
          update.run('active', owner.userId);
          revision = confirm(db, enable, { kind: 'enable', userId: owner.userId });
        }
      }
      expect(() => f.identity.spaces.openActiveLedger(spaceId)).toThrow(/not active/);
      const { request, historical } = restore(bundle, spaceId, owner.userId);
      expect(historical).toEqual(owner);
      expect(review(db, request, historical)).toBe('blocked');
    },
  );
});
