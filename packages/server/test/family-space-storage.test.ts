import { createHash, randomUUID } from 'node:crypto';
import {
  copyFileSync,
  existsSync,
  mkdtempSync,
  readFileSync,
  renameSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import Database from 'better-sqlite3';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { createSystemBackup, restoreSystemBackup, verifySystemBackup } from '../src/cli-system.js';
import { loadConfig, type AppConfig } from '../src/config.js';
import { initializeDatabase, openDatabase, type Db } from '../src/db/index.js';
import { openIdentityStore, type IdentityStore } from '../src/identity/store.js';
import { InvestmentService } from '../src/services/investment-service.js';
import { AccountBalanceService } from '../src/services/account-balance-service.js';
import { AI_PROVIDER_SETTING_KEY } from '../src/services/ai-types.js';
import { runFinancialOperation } from '../src/services/financial-operation-store.js';
import { acquireStorageLock, RESTORE_PENDING_FILE } from '../src/storage-lock.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { spaceFile, SPACE_SCHEMA_VERSION } from '../src/spaces/ledger.js';
import type { SpaceCheckpoint } from '../src/spaces/store.js';

let root: string;
let config: AppConfig;
let personal: Db;
let identity: IdentityStore;
let creator: string;
const operation = randomUUID();

// Windows can create junctions even without the file symlink privilege. Both
// must be rejected by lstat before following any component of the backup path.
function linkFixture(source: string, dest: string): void {
  try {
    symlinkSync(source, dest);
  } catch (err) {
    if (process.platform !== 'win32' || (err as NodeJS.ErrnoException).code !== 'EPERM') throw err;
    symlinkSync(path.dirname(source), dest, 'junction');
  }
}

function restart(spaceCheckpoint?: SpaceCheckpoint): void {
  identity.close();
  identity = openIdentityStore({ config, legacyDb: personal, spaceCheckpoint });
}

function expense(db: Db, actorId: string, amountCents: number): void {
  new TransactionService(db, { actorId }).create({
    type: 0,
    accountId: 'builtin-default-account',
    categoryId: 'builtin-expense-food',
    amountCents,
    date: Date.now() - 1000,
    note: '示例支出',
  });
}

function balance(db: Db): number {
  return new AccountBalanceService(db).balances().totalBalanceCents;
}

beforeEach(async () => {
  root = mkdtempSync(path.join(tmpdir(), 'jizhang-spaces-'));
  config = loadConfig({
    NODE_ENV: 'test',
    LOG_LEVEL: 'silent',
    JIZHANG_USERNAME: 'owner',
    JIZHANG_PASSWORD_HASH: 'example-placeholder',
    DATA_DIR: path.join(root, 'data'),
  });
  personal = openDatabase(config);
  initializeDatabase(personal, null);
  identity = openIdentityStore({ config, legacyDb: personal });
  creator = await identity.bootstrapPassword('owner', 'example-placeholder');
});

afterEach(() => {
  identity.close();
  personal.close();
  rmSync(root, { recursive: true, force: true });
});

describe('persistent family space directory', () => {
  it.each(['reserved', 'opened', 'seeded', 'initialized', 'published'] as const)(
    'finishes interrupted creation once after %s without touching private accounts',
    (phase) => {
      expense(personal, creator, 123);
      const binding = identity.getLedger(creator);
      restart((step) => {
        if (step === phase) throw new Error('interrupted');
      });
      expect(() => identity.spaces.create(creator, operation, '家庭')).toThrow('interrupted');
      const id = identity.db
        .prepare('SELECT space_id FROM space_directory')
        .pluck()
        .get() as string;
      if (phase !== 'published') {
        expect(() => identity.spaces.openActiveLedger(id)).toThrow(/available/);
        expect(identity.db.prepare('SELECT * FROM space_candidates').all()).toEqual([]);
        expect(() => createSystemBackup(config.dataDir, root)).toThrow(/incomplete space/i);
      }
      restart();
      restart();
      expect(identity.spaces.create(creator, operation.toUpperCase(), '家庭')).toBe(id);
      expect(() => identity.spaces.create(creator, operation, '另一名称')).toThrow(/mismatch/);
      expect(identity.db.prepare('SELECT * FROM space_candidates').all()).toEqual([
        { user_id: creator, space_id: id },
      ]);
      const db = identity.spaces.openActiveLedger(id);
      try {
        expect(db.prepare('SELECT role, user_id FROM space_members').all()).toEqual([
          { role: 'owner', user_id: creator },
        ]);
        expect(db.prepare('SELECT event, operation_id FROM space_audit').all()).toEqual([
          { event: 'created', operation_id: operation },
        ]);
        expect(balance(db)).toBe(0);
        expense(db, creator, 1234);
        expect(balance(db)).toBe(-1234);
        expect(() => initializeDatabase(db, null)).toThrow(/personal ledger/);
      } finally {
        db.close();
      }
      expect(identity.getLedger(creator)).toEqual(binding);
      expect(identity.listLedgers()).toHaveLength(1);
      expect(balance(personal)).toBe(-123);
    },
  );

  it('does not open a missing, misplaced or inaccessible published ledger', () => {
    const id = identity.spaces.create(creator, operation, '家庭');
    const other = identity.spaces.create(creator, randomUUID(), '生活');
    const first = path.join(config.dataDir, spaceFile(id));
    const second = path.join(config.dataDir, spaceFile(other));
    renameSync(first, path.join(root, 'saved.db'));
    expect(() => identity.spaces.openActiveLedger(id)).toThrow(/missing/i);
    expect(() => identity.spaces.create(creator, operation, '家庭')).toThrow(/missing/i);
    expect(existsSync(first)).toBe(false);
    renameSync(second, first);
    expect(() => identity.spaces.openActiveLedger(id)).toThrow(/identity/);
    expect(() => identity.spaces.openActiveLedger('../jizhang.db')).toThrow(/available/);
    const db = new Database(first, { readonly: true });
    try {
      expect(db.prepare('SELECT space_id FROM space_meta').pluck().get()).toBe(other);
    } finally {
      db.close();
    }
  });

  it('does not publish or seed a personal snapshot found in a pending slot', () => {
    savePrivateSetting();
    restart((phase) => {
      if (phase === 'opened') throw new Error('interrupted');
    });
    expect(() => identity.spaces.create(creator, operation, '家庭')).toThrow('interrupted');
    const id = identity.db.prepare('SELECT space_id FROM space_directory').pluck().get() as string;
    const file = path.join(config.dataDir, spaceFile(id));
    personal.prepare('VACUUM INTO ?').run(file);
    const original = readFileSync(file);
    expect(() => restart()).toThrow(/space table/);
    expect(readFileSync(file).equals(original)).toBe(true);
    expect(balance(personal)).toBe(-250);
    const auth = new Database(identity.dbFile, { readonly: true });
    try {
      expect(auth.prepare('SELECT state FROM space_directory').pluck().get()).toBe('creating');
      expect(auth.prepare('SELECT * FROM space_candidates').all()).toEqual([]);
    } finally {
      auth.close();
    }
  });

  it('rejects a second owner and will not replay creation after the owner grant changes', () => {
    const id = identity.spaces.create(creator, operation, '家庭');
    const db = identity.spaces.openActiveLedger(id);
    try {
      expect(() =>
        db
          .prepare("INSERT INTO space_members VALUES (?, ?, 'owner')")
          .run(randomUUID(), randomUUID()),
      ).toThrow(/unique/i);
      db.prepare("UPDATE space_members SET grant_id = ? WHERE role = 'owner'").run(randomUUID());
    } finally {
      db.close();
    }
    restart();
    expect(() => identity.spaces.create(creator, operation, '家庭')).toThrow(/ownership/);
    expect(identity.db.prepare('SELECT space_id FROM space_directory').pluck().all()).toEqual([id]);
  });

  it('requires a registered active creator before reserving a space', () => {
    expect(() => identity.spaces.create(randomUUID(), operation, '家庭')).toThrow(/creator/);
    expect(() => identity.spaces.create(creator, '../example', '家庭')).toThrow(/UUID/);
    identity.db.exec("UPDATE users SET status = 'disabled'");
    expect(() => identity.spaces.create(creator, operation, '家庭')).toThrow(/creator/);
    expect(identity.db.prepare('SELECT * FROM space_directory').all()).toEqual([]);
    expect(existsSync(path.join(config.dataDir, 'spaces'))).toBe(false);
  });
});

function updateSnapshot(bundle: string, relative: string, change: (db: Db) => void): void {
  const file = path.join(bundle, relative);
  const db = new Database(file, { fileMustExist: true });
  try {
    change(db);
  } finally {
    db.close();
  }
  refreshDigest(bundle, relative);
}

function refreshDigest(bundle: string, relative: string): void {
  const file = path.join(bundle, 'manifest.json');
  const manifest = JSON.parse(readFileSync(file, 'utf8')) as {
    files: { path: string; sha256: string }[];
  };
  manifest.files.find((entry) => entry.path === relative)!.sha256 = createHash('sha256')
    .update(readFileSync(path.join(bundle, relative)))
    .digest('hex');
  writeFileSync(file, JSON.stringify(manifest));
}

function openRestored(destination: string): void {
  identity.close();
  personal.close();
  config = { ...config, dataDir: destination, dbFile: path.join(destination, 'jizhang.db') };
  personal = openDatabase(config);
  initializeDatabase(personal, config.dataDir);
  identity = openIdentityStore({ config, legacyDb: personal });
}

const modelSetting = JSON.stringify({ model: 'example-placeholder' });

function savePrivateSetting(): void {
  personal
    .prepare('INSERT INTO settings (key, value_json, updated_at) VALUES (?, ?, ?)')
    .run(AI_PROVIDER_SETTING_KEY, modelSetting, Date.now());
  expense(personal, creator, 250);
}

function verifyPersonal(): void {
  expect(identity.getLedger(creator)?.dbFile).toBe(config.dbFile);
  expect(balance(personal)).toBe(-250);
  expect(
    personal
      .prepare('SELECT value_json FROM settings WHERE key = ?')
      .pluck()
      .get(AI_PROVIDER_SETTING_KEY),
  ).toBe(modelSetting);
  expect(
    personal.prepare("SELECT 1 FROM sqlite_master WHERE name LIKE 'space_%'").get(),
  ).toBeUndefined();
}

describe('v1 and v2 offline recovery', () => {
  it('keeps the shared base at 033 and restores private 034 investments and receipts in a mixed bundle', () => {
    const space = identity.spaces.create(creator, operation, '家庭');
    const ledger = identity.spaces.openActiveLedger(space);
    try {
      expect(ledger.prepare('SELECT MAX(version) FROM schema_migrations').pluck().get()).toBe(33);
      expect(ledger.prepare("SELECT 1 FROM sqlite_master WHERE name='investment_events'").get()).toBeUndefined();
      expense(ledger, creator, 250);
      expect(balance(ledger)).toBe(-250);
    } finally {
      ledger.close();
    }
    const service = new InvestmentService(personal, creator);
    const account = service.list().accounts[0]!;
    const input = { operationId: randomUUID(), expectedUserId: creator, accountId: account.id,
      expectedAccountUpdatedAt: account.updatedAt, name: '示例组合', date: Date.now() - 1000,
      expectedRevision: 0, kind: 'buy', quantityMicros: 1000000, amountCents: 1000, feeCents: 10, priceCents: 0 };
    const original = service.post(input);
    service.post({ ...input, operationId: randomUUID(), expectedRevision: 1, kind: 'quote',
      quantityMicros: 0, amountCents: 0, feeCents: 0, priceCents: 1200 });
    expect(balance(personal)).toBe(190);
    restart();
    const bundle = createSystemBackup(config.dataDir, root);
    expect(verifySystemBackup(bundle).version).toBe(2);
    const target = path.join(root, 'mixed');
    restoreSystemBackup(bundle, target);
    openRestored(target);
    restart();
    const recovered = new InvestmentService(personal, creator);
    expect(recovered.post(input)).toEqual(original);
    expect(recovered.list()).toMatchObject({ revision: 2, valueCents: 1200, totalGainCents: 190 });
    expect(balance(personal)).toBe(190);
    expect(() => identity.spaces.openActiveLedger(space)).toThrow(/not active/);
    const frozen = new Database(path.join(target, spaceFile(space)), { readonly: true });
    try {
      expect(balance(frozen)).toBe(-250);
    } finally {
      frozen.close();
    }
    updateSnapshot(bundle, 'jizhang.db', db => db.exec('DROP TABLE investment_events'));
    expect(() => verifySystemBackup(bundle)).toThrow(/investment_events/);
  });


  it('verifies and restores an unupgraded v1 installation, then upgrades exactly once', () => {
    savePrivateSetting();
    identity.db.exec(`
      DROP TABLE space_candidates;
      DROP TABLE space_directory;
      DELETE FROM identity_migrations WHERE version = 2;
    `);
    identity.close();
    const bundle = createSystemBackup(config.dataDir, root);
    expect(verifySystemBackup(bundle)).toMatchObject({
      version: 1,
      files: [{ path: 'auth.db' }, { path: 'jizhang.db' }],
    });
    const target = path.join(root, 'upgrade');
    restoreSystemBackup(bundle, target);
    openRestored(target);
    restart();
    verifyPersonal();
    expect(
      identity.db.prepare('SELECT version FROM identity_migrations ORDER BY version').pluck().all(),
    ).toEqual([1, 2]);
    expect(identity.db.prepare('SELECT * FROM space_directory').all()).toEqual([]);
    const upgraded = createSystemBackup(target, root);
    expect(verifySystemBackup(upgraded).version).toBe(2);
    expect(verifySystemBackup(bundle).version).toBe(1);
    const manifest = path.join(upgraded, 'manifest.json');
    writeFileSync(manifest, JSON.stringify({ ...verifySystemBackup(upgraded), version: 1 }));
    expect(() => verifySystemBackup(upgraded)).toThrow(/version/);
  });

  it('freezes an older snapshot after revocation, preserving private data, shared bills and history', async () => {
    savePrivateSetting();
    const register = async (name: string) =>
      (
        await identity.register(
          name,
          'example-placeholder',
          identity.createInvitation(creator).code,
        )
      ).id;
    const editor = await register('editor');
    const guest = await register('guest');
    const space = identity.spaces.create(editor, operation, '日常');
    const archived = identity.spaces.create(creator, operation, '历史');
    const archivedDb = identity.spaces.openActiveLedger(archived);
    try {
      archivedDb.exec("UPDATE space_meta SET state = 'archived'; DELETE FROM space_members;");
    } finally {
      archivedDb.close();
    }
    const grant = randomUUID();
    const receipt = randomUUID();
    const db = identity.spaces.openActiveLedger(space);
    try {
      const ownerGrant = db
        .prepare("SELECT grant_id FROM space_members WHERE role = 'owner'")
        .pluck()
        .get();
      expect(
        db.prepare('SELECT * FROM settings WHERE key = ?').get(AI_PROVIDER_SETTING_KEY),
      ).toBeUndefined();
      db.prepare("INSERT INTO space_members VALUES (?, ?, 'editor')").run(creator, grant);
      db.prepare("INSERT INTO space_invites VALUES (?, ?, ?, 'viewer', ?, 'pending')").run(
        randomUUID(),
        ownerGrant,
        guest,
        Date.now() + 60_000,
      );
      db.prepare("INSERT INTO space_transfers VALUES (?, ?, ?, 'pending')").run(
        randomUUID(),
        ownerGrant,
        grant,
      );
      runFinancialOperation(
        db,
        {
          operationId: receipt,
          actorId: creator,
          method: 'POST',
          now: Date.now(),
          resource: `/api/v1/spaces/${space}/transactions`,
          canonicalPayload: { grant, amountCents: 1234 },
        },
        () => {
          expense(db, creator, 1234);
          const id = db.prepare('SELECT id FROM transactions').pluck().get() as string;
          db.prepare(
            `INSERT INTO space_audit(created_at, actor_id, grant_id, event, resource_id, operation_id)
          VALUES (?, ?, ?, 'create', ?, ?)`,
          ).run(Date.now(), creator, grant, id, receipt);
          return { statusCode: 201, response: { id } };
        },
      );
    } finally {
      db.close();
    }
    restart();
    restart();
    expect(
      identity.db
        .prepare('SELECT user_id FROM space_candidates WHERE space_id = ? ORDER BY user_id')
        .pluck()
        .all(space),
    ).toEqual([creator, editor, guest].sort());
    expect(
      identity.db.prepare('SELECT * FROM space_candidates WHERE space_id = ?').get(archived),
    ).toBeUndefined();
    const bundle = createSystemBackup(config.dataDir, root);
    expect(verifySystemBackup(bundle).files).toHaveLength(6);
    const live = identity.spaces.openActiveLedger(space);
    try {
      live.exec(`UPDATE space_transfers SET state = 'revoked';
        UPDATE space_invites SET state = 'revoked'; DELETE FROM space_members WHERE role = 'editor'`);
    } finally {
      live.close();
    }
    restart();
    expect(identity.db.prepare('SELECT user_id FROM space_candidates').pluck().all()).toEqual([
      editor,
    ]);

    const target = path.join(root, 'restored');
    restoreSystemBackup(bundle, target);
    openRestored(target);
    restart();
    verifyPersonal();
    expect(identity.db.prepare('SELECT * FROM space_candidates').all()).toEqual([]);
    expect(() => identity.spaces.create(editor, operation, '日常')).toThrow(/ownership/);
    for (const [id, state] of [
      [space, 'frozen'],
      [archived, 'archived'],
    ] as const) {
      expect(() => identity.spaces.openActiveLedger(id)).toThrow(/not active/);
      const restored = new Database(path.join(target, spaceFile(id)), {
        readonly: true,
        fileMustExist: true,
      });
      try {
        expect(restored.prepare('SELECT state FROM space_meta').pluck().get()).toBe(state);
        expect(restored.prepare('SELECT * FROM space_members').all()).toEqual([]);
        expect(
          restored
            .prepare("SELECT count(*) FROM space_audit WHERE event = 'restored'")
            .pluck()
            .get(),
        ).toBe(1);
        if (id === space) {
          expect(restored.prepare('SELECT state FROM space_invites').pluck().get()).toBe('revoked');
          expect(restored.prepare('SELECT state FROM space_transfers').pluck().get()).toBe(
            'revoked',
          );
          expect(
            restored
              .prepare("SELECT role FROM space_audit WHERE event = 'restore-revoke' ORDER BY role")
              .pluck()
              .all(),
          ).toEqual(['editor', 'owner']);
          expect(
            restored
              .prepare('SELECT grant_id FROM space_audit WHERE operation_id = ?')
              .pluck()
              .get(receipt),
          ).toBe(grant);
          expect(
            restored
              .prepare('SELECT actor_id FROM financial_operations WHERE operation_id = ?')
              .pluck()
              .get(receipt),
          ).toBe(creator);
          expect(balance(restored)).toBe(-1234);
        }
      } finally {
        restored.close();
      }
    }
    expect(verifySystemBackup(bundle).files).toHaveLength(6);
    const frozen = createSystemBackup(target, root);
    expect(verifySystemBackup(frozen).files).toHaveLength(6);
    restoreSystemBackup(frozen, path.join(root, 'restored-twice'));
  });

  it.each([
    ['personal setting', `INSERT INTO settings VALUES ('${AI_PROVIDER_SETTING_KEY}', '{}', 1)`],
    ['missing receipts', 'DROP TABLE financial_operations'],
    ['personal investments', 'CREATE TABLE investment_events (revision INTEGER PRIMARY KEY)'],
    ['no owner', "DELETE FROM space_members WHERE role = 'owner'"],
    ['unknown member', "UPDATE space_members SET user_id = 'unknown'"],
    ['unrecognized version', 'UPDATE space_meta SET version = ' + (SPACE_SCHEMA_VERSION + 1)],
    ['missing operation ledger', 'DROP TABLE space_operations'],
    ['missing export ledger', 'DROP TABLE space_exports'],
    [
      'incomplete migrations',
      'DELETE FROM schema_migrations WHERE version = (SELECT MAX(version) FROM schema_migrations)',
    ],
    ['wrong space', "UPDATE space_meta SET space_id = 'other'"],
    [
      'unknown invitee',
      `INSERT INTO space_invites
      SELECT 'offer', grant_id, 'unknown', 'viewer', 123, 'pending' FROM space_members`,
    ],
  ] as const)(
    'rejects %s even with an updated digest, before creating a destination',
    (label, sql) => {
      const space = identity.spaces.create(creator, operation, '家庭');
      const bundle = createSystemBackup(config.dataDir, root);
      updateSnapshot(bundle, spaceFile(space), (db) => db.exec(sql));
      const target = path.join(root, 'failed');
      expect(() => restoreSystemBackup(bundle, target), label).toThrow(/space/i);
      expect(existsSync(target)).toBe(false);
    },
  );

  it('rejects swapped files, omitted spaces, stray files and symbolic links', () => {
    const first = spaceFile(identity.spaces.create(creator, operation, '家庭'));
    const second = spaceFile(identity.spaces.create(creator, randomUUID(), '生活'));
    const bundle = createSystemBackup(config.dataDir, root);
    const manifest = verifySystemBackup(bundle);
    const extra = path.join(bundle, 'extra.db');
    copyFileSync(path.join(bundle, first), extra);
    expect(() => verifySystemBackup(bundle)).toThrow(/unexpected/i);
    rmSync(extra);
    const file = path.join(bundle, 'manifest.json');
    writeFileSync(
      file,
      JSON.stringify({ ...manifest, files: manifest.files.filter((item) => item.path !== first) }),
    );
    expect(() => verifySystemBackup(bundle)).toThrow(/bindings/);
    writeFileSync(file, JSON.stringify(manifest));
    copyFileSync(path.join(bundle, second), path.join(bundle, first));
    refreshDigest(bundle, first);
    expect(() => verifySystemBackup(bundle)).toThrow(/identity/);
    rmSync(path.join(bundle, first));
    linkFixture(path.join(bundle, second), path.join(bundle, first));
    expect(() => verifySystemBackup(bundle)).toThrow(/symlink/);
    const original = path.join(config.dataDir, first);
    renameSync(original, path.join(root, 'away.db'));
    expect(() => createSystemBackup(config.dataDir, root)).toThrow();
    expect(existsSync(original)).toBe(false);
    linkFixture(config.dbFile, original);
    expect(() => identity.spaces.openActiveLedger(first.split('/')[1]!)).toThrow(/invalid/i);
    expect(() => createSystemBackup(config.dataDir, root)).toThrow();
  });

  it('refuses a disabled space owner even when the identity hash matches', () => {
    identity.spaces.create(creator, operation, '家庭');
    const bundle = createSystemBackup(config.dataDir, root);
    updateSnapshot(bundle, 'auth.db', (db) => db.exec("UPDATE users SET status = 'disabled'"));
    expect(() => verifySystemBackup(bundle)).toThrow(/member identity/);
  });

  it('leaves startup blocked if recording the recovery event fails', () => {
    const relative = spaceFile(identity.spaces.create(creator, operation, '家庭'));
    const bundle = createSystemBackup(config.dataDir, root);
    updateSnapshot(bundle, relative, (db) =>
      db.exec(`
      CREATE TRIGGER interrupt_restore BEFORE INSERT ON space_audit WHEN NEW.event = 'restored'
      BEGIN SELECT RAISE(ABORT, 'restore interrupted'); END;
    `),
    );
    const target = path.join(root, 'partial');
    expect(() => restoreSystemBackup(bundle, target)).toThrow('restore interrupted');
    expect(existsSync(path.join(target, RESTORE_PENDING_FILE))).toBe(true);
    expect(() => acquireStorageLock(target)).toThrow(/incomplete restore/);
    expect(verifySystemBackup(bundle).files).toHaveLength(3);
  });
});
