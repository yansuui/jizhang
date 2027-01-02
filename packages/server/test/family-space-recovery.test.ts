import { randomUUID } from 'node:crypto';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import { describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { createSystemBackup, restoreSystemBackup, verifySystemBackup } from '../src/cli-system.js';
import { openDatabase, type Db } from '../src/db/index.js';
import { openIdentityStore } from '../src/identity/store.js';
import { AccountBalanceService } from '../src/services/account-balance-service.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { spaceFile, SPACE_SCHEMA_VERSION } from '../src/spaces/ledger.js';
import { SpaceStore } from '../src/spaces/store.js';
import {
  useFamilySpace,
  write,
  type FamilyGrant,
  type FamilyUser,
} from './helpers/family-space.js';

const f = useFamilySpace();
const base = '/api/v1/spaces';
const now = () => f.now;

// Independent connections can inspect an unpublished or frozen ledger without
// relying on the online pool to authorize it.
function ledger(id: string, work: (db: Db) => void, root = f.config.dataDir) {
  const db = new Database(join(root, spaceFile(id)), { fileMustExist: true });
  try {
    work(db);
  } finally {
    db.close();
  }
}

async function restart() {
  await f.app.close();
  f.identity.close();
  f.identity = openIdentityStore({ config: f.config, legacyDb: f.db, now });
  f.app = buildApp({ config: f.config, db: f.db, identityStore: f.identity, now });
  await f.app.ready();
}

async function discover(user: FamilyUser) {
  const response = await f.request(user, 'GET', base);
  expect(response.statusCode, response.body).toBe(200);
  return response.json();
}

function setStatus(user: FamilyUser, status: 'active' | 'disabled') {
  f.identity.db.prepare('UPDATE users SET status = ? WHERE id = ?').run(status, user.userId);
}

async function invite(space: FamilyGrant, user: FamilyUser) {
  const response = await f.request(
    f.owner,
    'POST',
    base + '/' + space.spaceId + '/invitations',
    write(f.owner, space, { recipientId: user.userId }),
  );
  expect(response.statusCode, response.body).toBe(201);
  return response.json<{ invitationId: string }>().invitationId;
}

async function proposeTransfer(space: FamilyGrant, member: FamilyGrant) {
  const memberId = f.member.userId;
  const response = await f.request(
    f.owner,
    'POST',
    base + '/' + space.spaceId + '/members/' + memberId + '/actions',
    write(f.owner, space, { action: 'transfer', memberId, targetGrantId: member.grantId }),
  );
  expect(response.statusCode, response.body).toBe(200);
  return response.json<{ transferId: string }>().transferId;
}

// The original space schema is still the first step of initialization. Undo
// only the two empty v2 tables and version bump before opening the old store.
function legacySpace() {
  const id = f.identity.spaces.create(f.owner.userId, randomUUID(), '旧空间');
  ledger(id, (db) => {
    db.exec(
      'DROP TABLE space_operations; DROP TABLE space_exports; UPDATE space_meta SET version = 1;',
    );
    new TransactionService(db, { actorId: f.owner.userId }).create({
      type: 0,
      accountId: 'builtin-default-account',
      categoryId: 'builtin-expense-food',
      amountCents: 1234,
      date: f.now,
      note: '家庭晚餐',
    });
  });
  return id;
}

function checkUpgrade(db: Db, state: 'active' | 'frozen') {
  expect(db.prepare('SELECT version, state FROM space_meta').get()).toEqual({
    version: SPACE_SCHEMA_VERSION,
    state,
  });
  expect(db.prepare('SELECT * FROM space_operations').all()).toEqual([]);
  expect(db.prepare('SELECT * FROM space_exports').all()).toEqual([]);
  expect(new AccountBalanceService(db).balances().totalBalanceCents).toBe(-1234);
}

describe('space schema v1 in an identity v2 installation', () => {
  it('upgrades in place once, preserving grants, audit and bills, then accepts new operations', async () => {
    const id = legacySpace();
    const grant = randomUUID();
    ledger(id, (db) =>
      db.prepare("INSERT INTO space_members VALUES (?, ?, 'viewer')").run(f.member.userId, grant),
    );
    expect(f.identity.spaces.candidates(f.member.userId)).toEqual([]);
    f.identity.db.exec(
      'DROP TRIGGER disable_space_account; DROP TRIGGER wait_for_space_revocations;',
    );
    await restart();
    await restart();
    ledger(id, (db) => {
      checkUpgrade(db, 'active');
      expect(db.prepare('SELECT event FROM space_audit').pluck().all()).toEqual(['created']);
    });
    expect((await discover(f.member)).spaces).toMatchObject([
      { spaceId: id, role: 'viewer', grantId: grant },
    ]);
    const [owner] = (await discover(f.owner)).spaces;
    await invite(owner, f.other);
    setStatus(f.member, 'disabled');
    expect(() => setStatus(f.member, 'active')).toThrow(/Incomplete space revocation/);
    expect((await discover(f.other)).invitations).toMatchObject([{ spaceId: id }]);
    ledger(id, (db) => expect(db.prepare('SELECT * FROM space_operations').all()).toHaveLength(1));
  });

  it('restores a pre-upgrade bundle frozen, with historical ownership and no usable session', () => {
    const id = legacySpace();
    const bundle = createSystemBackup(f.config.dataDir, f.root);
    expect(verifySystemBackup(bundle).version).toBe(2);
    const dataDir = join(f.root, 'restored');
    restoreSystemBackup(bundle, dataDir);
    const config = { ...f.config, dataDir, dbFile: join(dataDir, 'jizhang.db') };
    const personal = openDatabase(config);
    try {
      for (let attempt = 0; attempt < 2; attempt++) {
        const restored = openIdentityStore({ config, legacyDb: personal, now });
        try {
          expect(restored.db.prepare('SELECT * FROM sessions').all()).toEqual([]);
          expect(restored.spaces.candidates(f.owner.userId)).toEqual([]);
          expect(() => restored.spaces.openActiveLedger(id)).toThrow(/not active/);
        } finally {
          restored.close();
        }
      }
      ledger(
        id,
        (db) => {
          checkUpgrade(db, 'frozen');
          expect(db.prepare('SELECT * FROM space_members').all()).toEqual([]);
          expect(
            db.prepare('SELECT event, resource_id FROM space_audit ORDER BY seq').all(),
          ).toEqual([
            { event: 'created', resource_id: id },
            { event: 'restore-revoke', resource_id: f.owner.userId },
            { event: 'restored', resource_id: id },
          ]);
        },
        dataDir,
      );
      expect(verifySystemBackup(bundle).version).toBe(2);
    } finally {
      personal.close();
    }
  });

  it('rolls back both new tables on interrupted upgrade and retries cleanly', async () => {
    const id = legacySpace();
    ledger(id, (db) =>
      db.exec(
        "CREATE TRIGGER stop_upgrade BEFORE UPDATE OF version ON space_meta BEGIN SELECT RAISE(ABORT, 'stop upgrade'); END;",
      ),
    );
    await expect(restart()).rejects.toThrow('stop upgrade');
    ledger(id, (db) => {
      expect(db.prepare('SELECT version FROM space_meta').pluck().get()).toBe(1);
      expect(
        db
          .prepare(
            "SELECT name FROM sqlite_master WHERE name IN ('space_operations', 'space_exports')",
          )
          .all(),
      ).toEqual([]);
      db.exec('DROP TRIGGER stop_upgrade');
    });
    await restart();
    ledger(id, (db) => checkUpgrade(db, 'active'));
  });

  it.each(['DROP TABLE space_operations', 'UPDATE space_meta SET version = 1'])(
    'rejects mismatched schema tables on both backup and startup after %s',
    async (sql) => {
      const { spaceId } = await f.create();
      ledger(spaceId, (db) => db.exec(sql));
      expect(() => createSystemBackup(f.config.dataDir, f.root)).toThrow(/space schema/i);
      await expect(restart()).rejects.toThrow(/space schema/i);
    },
  );
});

it('rebuilds missed invitation changes only once and never serves a stale candidate', async () => {
  const space = await f.create();
  const { spaceId } = space;
  const url = base + '/' + spaceId + '/invitations';
  const revision = () => f.identity.spaces.record(spaceId).indexed_revision;
  // Fail inside publication, after the directory revision update. The failed
  // projection must roll back as a unit while the space operation stays durable.
  const interrupt = () =>
    f.identity.db.exec(
      "CREATE TEMP TRIGGER stop_index BEFORE INSERT ON space_candidates BEGIN SELECT RAISE(ABORT, 'stop index'); END;",
    );
  const initial = revision();
  interrupt();
  const sent = await f.request(
    f.owner,
    'POST',
    url,
    write(f.owner, space, { recipientId: f.member.userId }),
  );
  expect(sent.statusCode).toBe(503);
  expect(revision()).toBe(initial);
  expect(f.identity.spaces.candidates(f.owner.userId)).toEqual([spaceId]);
  expect(f.identity.spaces.candidates(f.member.userId)).toEqual([]);
  await restart();
  const published = revision();
  expect(published).toBeGreaterThan(initial);
  const { invitations } = await discover(f.member);
  expect(invitations).toMatchObject([{ spaceId }]);
  const { invitationId } = invitations[0];
  interrupt();
  const revoked = await f.request(
    f.owner,
    'POST',
    url + '/' + invitationId + '/actions',
    write(f.owner, space, { action: 'revoke', invitationId }),
  );
  expect(revoked.statusCode).toBe(503);
  expect(revision()).toBe(published);
  expect(f.identity.spaces.candidates(f.member.userId)).toEqual([spaceId]);
  expect(await discover(f.member)).toMatchObject({ spaces: [], invitations: [] });
  await restart();
  expect(revision()).toBeGreaterThan(published);
  expect(f.identity.spaces.candidates(f.member.userId)).toEqual([]);
  ledger(spaceId, (db) => {
    expect(db.prepare('SELECT index_revision FROM space_meta').pluck().get()).toBe(revision());
    expect(db.prepare('SELECT event FROM space_audit ORDER BY seq').pluck().all()).toEqual([
      'created',
      'invite',
      'revoke-invite',
    ]);
  });
  interrupt();
  expect(() => f.identity.spaces.recover()).not.toThrow();
});

it('keeps both sides of an ownership transfer frozen when restoring either backup', async () => {
  const name = '家庭';
  const space = await f.create(f.owner, name);
  const member = await f.join(space);
  const transferId = await proposeTransfer(space, member);
  const before = createSystemBackup(f.config.dataDir, join(f.root, 'before'));
  const accepted = await f.request(
    f.member,
    'POST',
    base + '/' + space.spaceId + '/actions',
    write(f.member, member, { action: 'accept-transfer', transferId }),
  );
  expect(accepted.statusCode).toBe(200);
  const successor = accepted.json<FamilyGrant>();
  expect(successor.role).toBe('owner');
  const after = createSystemBackup(f.config.dataDir, join(f.root, 'after'));

  // Both snapshots verify. Only one includes the completed transfer. Neither is
  // evidence that a historical grant still belongs to the current owner.
  for (const [bundle, owner, grant, state] of [
    [before, f.owner, space, 'revoked'],
    [after, f.member, successor, 'accepted'],
  ] as const) {
    expect(verifySystemBackup(bundle).version).toBe(2);
    const dataDir = join(f.root, 'restored-' + state);
    restoreSystemBackup(bundle, dataDir);
    const config = { ...f.config, dataDir, dbFile: join(dataDir, 'jizhang.db') };
    const personal = openDatabase(config);
    try {
      const restored = openIdentityStore({ config, legacyDb: personal, now });
      try {
        expect(restored.spaces.candidates(f.owner.userId)).toEqual([]);
        expect(restored.spaces.candidates(f.member.userId)).toEqual([]);
        expect(() => restored.spaces.openActiveLedger(space.spaceId)).toThrow(/not active/);
        // Reusing a display name starts a separate book, even for the historical owner.
        const other = restored.spaces.create(owner.userId, randomUUID(), name);
        expect(other).not.toBe(space.spaceId);
        expect(restored.spaces.candidates(owner.userId)).toEqual([other]);
      } finally {
        restored.close();
      }
      ledger(
        space.spaceId,
        (db) => {
          expect(db.prepare('SELECT state FROM space_meta').pluck().get()).toBe('frozen');
          expect(db.prepare('SELECT * FROM space_members').all()).toEqual([]);
          expect(db.prepare('SELECT state FROM space_transfers').pluck().all()).toEqual([state]);
          expect(
            db
              .prepare(
                "SELECT resource_id, grant_id FROM space_audit WHERE event = 'restore-revoke' AND role = 'owner'",
              )
              .all(),
          ).toEqual([{ resource_id: owner.userId, grant_id: grant.grantId }]);
        },
        dataDir,
      );
    } finally {
      personal.close();
    }
  }
});

describe('account deactivation across registered spaces', () => {
  it('ends sessions first, revokes grants, transfer and invitations, and requires a fresh grant after reactivation', async () => {
    const space = await f.create();
    const member = await f.join(space);
    await proposeTransfer(space, member);
    const retained = await invite(space, f.other);
    const other = await f.create(f.owner, '另一空间');
    const revoked = await invite(other, f.member);
    const binding = f.identity.getLedger(f.member.userId);
    setStatus(f.member, 'disabled');
    expect((await f.request(f.member, 'GET', base)).statusCode).toBe(401);
    expect(
      f.identity.db.prepare('SELECT 1 FROM sessions WHERE user_id = ?').get(f.member.userId),
    ).toBeUndefined();
    expect(() => setStatus(f.member, 'active')).toThrow(/Incomplete space revocation/);
    expect((await discover(f.other)).invitations).toMatchObject([{ invitationId: retained }]);
    expect(f.identity.spaces.candidates(f.member.userId)).toEqual([]);
    ledger(space.spaceId, (db) => {
      expect(db.prepare('SELECT user_id, role FROM space_members').all()).toEqual([
        { user_id: f.owner.userId, role: 'owner' },
      ]);
      expect(db.prepare('SELECT state FROM space_transfers').pluck().get()).toBe('revoked');
      expect(
        db.prepare("SELECT grant_id FROM space_audit WHERE event = 'disable-revoke'").pluck().all(),
      ).toEqual([member.grantId]);
    });
    ledger(other.spaceId, (db) => {
      expect(db.prepare('SELECT state FROM space_invites').pluck().get()).toBe('revoked');
      expect(
        db
          .prepare("SELECT resource_id FROM space_audit WHERE event = 'disable-invite'")
          .pluck()
          .all(),
      ).toEqual([revoked]);
    });
    setStatus(f.member, 'active');
    expect(f.identity.getLedger(f.member.userId)).toEqual(binding);
    expect((await f.request(f.member, 'GET', base)).statusCode).toBe(401);
    const fresh = f.signIn(f.member.userId);
    expect(await discover(fresh)).toMatchObject({ spaces: [], invitations: [] });
    const rejoined = await f.join(space, fresh);
    expect(rejoined.grantId).not.toBe(member.grantId);
  });

  it('freezes an unavailable owner’s space without promoting the transfer recipient', async () => {
    const space = await f.create();
    const member = await f.join(space);
    await proposeTransfer(space, member);
    await invite(space, f.other);
    setStatus(f.owner, 'disabled');
    expect((await discover(f.member)).spaces).toEqual([]);
    expect((await discover(f.other)).invitations).toEqual([]);
    setStatus(f.owner, 'active');
    await restart();
    expect((await discover(f.signIn(f.owner.userId))).spaces).toEqual([]);
    expect(() => f.identity.spaces.openActiveLedger(space.spaceId)).toThrow(/not active/);
    expect(f.identity.db.prepare('SELECT * FROM space_candidates').all()).toEqual([]);
    ledger(space.spaceId, (db) => {
      expect(db.prepare('SELECT state FROM space_meta').pluck().get()).toBe('frozen');
      expect(db.prepare('SELECT * FROM space_members').all()).toEqual([]);
      expect(
        db
          .prepare('SELECT state FROM space_invites WHERE recipient_id = ?')
          .pluck()
          .get(f.other.userId),
      ).toBe('revoked');
      expect(db.prepare('SELECT state FROM space_transfers').pluck().get()).toBe('revoked');
      expect(
        db
          .prepare("SELECT grant_id FROM space_audit WHERE event = 'disable-revoke' ORDER BY role")
          .pluck()
          .all(),
      ).toEqual([member.grantId, space.grantId]);
    });
  });

  it('keeps the account disabled after a ledger failure and retries the full revocation on restart', async () => {
    const space = await f.create();
    const member = await f.join(space);
    await proposeTransfer(space, member);
    ledger(space.spaceId, (db) =>
      db.exec(
        "CREATE TRIGGER stop_revoke BEFORE DELETE ON space_members BEGIN SELECT RAISE(ABORT, 'stop revoke'); END;",
      ),
    );
    setStatus(f.member, 'disabled');
    expect((await f.request(f.owner, 'GET', base)).statusCode).toBe(503);
    expect(() => setStatus(f.member, 'active')).toThrow(/Incomplete space revocation/);
    await expect(restart()).rejects.toThrow('stop revoke');
    ledger(space.spaceId, (db) => {
      expect(db.prepare('SELECT state FROM space_transfers').pluck().get()).toBe('pending');
      expect(
        db.prepare("SELECT 1 FROM space_audit WHERE event = 'disable-revoke'").get(),
      ).toBeUndefined();
      db.exec('DROP TRIGGER stop_revoke');
    });
    await restart();
    await restart();
    ledger(space.spaceId, (db) => {
      expect(db.prepare('SELECT state FROM space_transfers').pluck().get()).toBe('revoked');
      expect(
        db.prepare("SELECT grant_id FROM space_audit WHERE event = 'disable-revoke'").pluck().all(),
      ).toEqual([member.grantId]);
    });
    expect(f.identity.spaces.candidates(f.member.userId)).toEqual([]);
    setStatus(f.member, 'active');
    expect((await discover(f.signIn(f.member.userId))).spaces).toEqual([]);
  });

  it('publishes a frozen reservation when owner revocation committed before an interrupted directory update', async () => {
    const store = new SpaceStore(f.identity.db, f.config.dataDir, now, (phase) => {
      if (phase === 'initialized') throw new Error('stop creation');
    });
    expect(() => store.create(f.owner.userId, randomUUID(), '家庭')).toThrow('stop creation');
    const id = f.identity.db
      .prepare('SELECT space_id FROM space_directory')
      .pluck()
      .get() as string;
    setStatus(f.owner, 'disabled');
    f.identity.db.exec(
      "CREATE TEMP TRIGGER stop_publish BEFORE UPDATE ON space_directory BEGIN SELECT RAISE(ABORT, 'stop publish'); END;",
    );
    expect(() => f.identity.spaces.finishRevocations()).toThrow('stop publish');
    expect(() => setStatus(f.owner, 'active')).toThrow(/Incomplete space revocation/);
    ledger(id, (db) =>
      expect(db.prepare('SELECT state FROM space_meta').pluck().get()).toBe('frozen'),
    );
    await restart();
    expect(f.identity.spaces.record(id).state).toBe('ready');
    setStatus(f.owner, 'active');
    expect((await discover(f.signIn(f.owner.userId))).spaces).toEqual([]);
    ledger(id, (db) => {
      expect(db.prepare('SELECT * FROM space_members').all()).toEqual([]);
      expect(
        db
          .prepare("SELECT resource_id FROM space_audit WHERE event = 'disable-revoke'")
          .pluck()
          .all(),
      ).toEqual([f.owner.userId]);
    });
  });
});
