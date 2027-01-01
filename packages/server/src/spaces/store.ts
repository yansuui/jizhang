import { randomUUID } from 'node:crypto';
import { closeSync, lstatSync, mkdirSync, openSync } from 'node:fs';
import path from 'node:path';
import Database from 'better-sqlite3';
import type { Db } from '../db/index.js';
import { requireFinancialOperationId } from '../services/financial-operation-store.js';
import { invalid, missing, SpaceError } from './access.js';
import {
  initializeSpace,
  revokeDisabled,
  SPACE_SCHEMA_VERSION,
  spaceFile,
  upgradeSpace,
  verifySpace,
  type SpaceRecord,
  type SpaceStatus,
} from './ledger.js';

export type SpaceCheckpoint = (
  phase: 'reserved' | 'opened' | 'seeded' | 'initialized' | 'published',
) => void;

function checkSpacePath(file: string, creating: boolean): void {
  for (const dir of [path.dirname(path.dirname(file)), path.dirname(file)]) {
    if (creating && !lstatSync(dir, { throwIfNoEntry: false })) mkdirSync(dir, { mode: 0o700 });
    if (!lstatSync(dir, { throwIfNoEntry: false })?.isDirectory())
      throw new Error('Missing or invalid space directory.');
  }
  for (const suffix of ['-wal', '-shm', '-journal']) {
    const sidecar = lstatSync(file + suffix, { throwIfNoEntry: false });
    if (
      sidecar &&
      (!sidecar.isFile() || sidecar.nlink !== 1 || !lstatSync(file, { throwIfNoEntry: false }))
    )
      throw new Error('Invalid space database sidecar.');
  }
}

/** A cached connection may outlive a change to the file or its parent directory. */
export function spaceFileIdentity(file: string): string {
  checkSpacePath(file, false);
  const stat = lstatSync(file, { bigint: true });
  if (!stat.isFile() || stat.nlink !== 1n) throw new Error('Invalid shared ledger file.');
  return stat.dev + ':' + stat.ino;
}

/** Only a recorded, unpublished reservation can ever create a file. */
function connect(root: string, record: SpaceRecord): Db {
  const file = path.join(root, spaceFile(record.space_id));
  const creating = record.state === 'creating';
  checkSpacePath(file, creating);
  const info = lstatSync(file, { throwIfNoEntry: false });
  if (!info && creating) closeSync(openSync(file, 'wx', 0o600));
  else if (!info?.isFile() || info.nlink !== 1) throw new Error('Missing or invalid space ledger.');
  return new Database(file, { fileMustExist: true });
}

/** Storage lifecycle only. No identity, role or active grant is inferred from a candidate. */
export class SpaceStore {
  constructor(
    private readonly identity: Db,
    private readonly root: string,
    private readonly now: () => number,
    private readonly checkpoint?: SpaceCheckpoint,
  ) {}

  readonly activeUser = (userId: string): boolean =>
    !!this.identity.prepare("SELECT 1 FROM users WHERE id = ? AND status = 'active'").get(userId);

  create(creatorId: string, requestId: string, name: string): string {
    if (this.identity.inTransaction)
      throw new Error('Space creation requires a durable reservation.');
    if (!this.activeUser(creatorId)) throw new Error('Active space creator required.');
    const operationId = requireFinancialOperationId(requestId);
    if (!name || name !== name.trim() || name.length > 64 || /[\p{Cc}\p{Cs}]/u.test(name))
      invalid();
    const record = this.identity
      .transaction(() => {
        const existing = this.identity
          .prepare('SELECT * FROM space_directory WHERE creator_id = ? AND operation_id = ?')
          .get(creatorId, operationId) as SpaceRecord | undefined;
        if (existing) {
          if (existing.name !== name)
            throw new SpaceError(
              409,
              'SPACE_OPERATION_MISMATCH',
              'Space creation operation mismatch.',
            );
          return existing;
        }
        return this.identity
          .prepare(
            `INSERT INTO space_directory
        (space_id, creator_id, operation_id, name, created_at, state)
        VALUES (?, ?, ?, ?, ?, 'creating') RETURNING *`,
          )
          .get(randomUUID(), creatorId, operationId, name, this.now()) as SpaceRecord;
      })
      .immediate();
    this.checkpoint?.('reserved');
    this.reconcile(record, true);
    return record.space_id;
  }

  recover(): void {
    const disabled = new Set(
      this.identity
        .prepare("SELECT id FROM users WHERE status = 'disabled'")
        .pluck()
        .all() as string[],
    );
    const records = this.identity.prepare('SELECT * FROM space_directory').all() as SpaceRecord[];
    for (const record of records) this.reconcile(record, false, disabled);
    const clear = this.identity.prepare("DELETE FROM identity_metadata WHERE key = 'revoke:' || ?");
    for (const id of disabled) clear.run(id);
  }

  /** A disabled account stays blocked if any ledger could not be processed. */
  finishRevocations(): void {
    if (
      this.identity
        .prepare("SELECT 1 FROM identity_metadata WHERE key GLOB 'revoke:*' LIMIT 1")
        .get()
    )
      this.recover();
  }

  private reconcile(
    record: SpaceRecord,
    replay: boolean,
    disabled: ReadonlySet<string> = new Set(),
  ): void {
    const db = connect(this.root, record);
    try {
      db.pragma('foreign_keys = ON');
      db.pragma('synchronous = FULL');
      const creating = record.state === 'creating';
      if (creating) {
        this.checkpoint?.('opened');
        if (!this.activeUser(record.creator_id) && !disabled.has(record.creator_id))
          throw new Error('Inactive space creator.');
        if (!db.prepare('SELECT 1 FROM sqlite_master LIMIT 1').get()) {
          db.pragma('journal_mode = WAL');
          initializeSpace(db, record, () => this.checkpoint?.('seeded'));
        }
        if (db.pragma('quick_check', { simple: true }) !== 'ok')
          throw new Error('New space ledger failed verification.');
        this.checkpoint?.('initialized');
      }
      db.transaction(() => {
        const affected = new Set<string>();
        const meta = verifySpace(db, record, (id) => {
          if (!disabled.has(id)) return this.activeUser(id);
          affected.add(id);
          return true;
        });
        // The space commit may survive a crash before the directory was published.
        // Only a recorded revocation of the original owner's exact grant can
        // finish this reservation frozen. A create retry still requires ownership.
        const frozenDuringCreation =
          creating &&
          !replay &&
          meta.state === 'frozen' &&
          disabled.has(record.creator_id) &&
          db
            .prepare(
              "SELECT 1 FROM space_audit WHERE event = 'disable-revoke' AND role = 'owner' AND resource_id = ? AND grant_id = ?",
            )
            .get(record.creator_id, meta.originalGrant);
        if (
          (creating || replay) &&
          !frozenDuringCreation &&
          (meta.state !== 'active' ||
            !db
              .prepare(
                "SELECT 1 FROM space_members WHERE role = 'owner' AND user_id = ? AND grant_id = ?",
              )
              .get(record.creator_id, meta.originalGrant))
        ) {
          throw new SpaceError(404, 'NOT_FOUND', 'Original space ownership is no longer active.');
        }
        if (meta.version === 1) upgradeSpace(db);
        for (const id of affected) revokeDisabled(db, id, this.now());
        if (affected.size > 0) verifySpace(db, record, this.activeUser);
      }).immediate();
      // Never publish a change that may still roll back in the ledger.
      this.syncIndex(db, record.space_id);
      if (creating) this.checkpoint?.('published');
    } finally {
      db.close();
    }
  }

  record(spaceId: string): SpaceRecord {
    const record = this.identity
      .prepare("SELECT * FROM space_directory WHERE space_id = ? AND state = 'ready'")
      .get(spaceId) as SpaceRecord | undefined;
    if (!record) throw new SpaceError(404, 'NOT_FOUND', 'Space is not available.');
    return record;
  }

  candidates(userId: string): string[] {
    return this.identity
      .prepare(
        `SELECT space_id FROM space_candidates JOIN space_directory USING(space_id)
      WHERE user_id = ? AND state = 'ready' ORDER BY created_at, space_id`,
      )
      .pluck()
      .all(userId) as string[];
  }

  /** Acquire the ledger lock first, then re-read the directory. A second writer
   * can finish in the gap between commit and publication, so publish the latest revision. */
  syncIndex(db: Db, spaceId: string): void {
    db.transaction(() => {
      const record = this.identity
        .prepare('SELECT * FROM space_directory WHERE space_id = ?')
        .get(spaceId) as SpaceRecord | undefined;
      if (!record) missing();
      this.publish(db, record, verifySpace(db, record, this.activeUser));
    }).immediate();
  }

  private publish(db: Db, record: SpaceRecord, meta: SpaceStatus): void {
    if (record.state === 'ready' && record.indexed_revision === meta.index_revision) return;
    const candidates =
      meta.state === 'active'
        ? db
            .prepare(
              `
      SELECT user_id FROM space_members
      UNION SELECT recipient_id FROM space_invites WHERE state = 'pending'
    `,
            )
            .pluck()
            .all()
        : [];
    this.identity
      .transaction(() => {
        const result = this.identity
          .prepare(
            `UPDATE space_directory SET state = 'ready', indexed_revision = ?
        WHERE space_id = ? AND state = ? AND indexed_revision = ?`,
          )
          .run(meta.index_revision, record.space_id, record.state, record.indexed_revision);
        if (result.changes !== 1) throw new Error('Space directory changed during publication.');
        this.identity
          .prepare('DELETE FROM space_candidates WHERE space_id = ?')
          .run(record.space_id);
        const add = this.identity.prepare(
          'INSERT INTO space_candidates(user_id, space_id) VALUES (?, ?)',
        );
        for (const userId of candidates) add.run(userId, record.space_id);
      })
      .immediate();
  }

  /** Internal connection only. The caller owns the handle and must authorize each transaction. */
  openActiveLedger(spaceId: string): Db {
    const record = this.record(spaceId);
    const db = connect(this.root, record);
    try {
      db.pragma('foreign_keys = ON');
      const status = db.transaction(() => verifySpace(db, record, this.activeUser))();
      if (status.state !== 'active') throw new SpaceError(404, 'NOT_FOUND', 'Space is not active.');
      if (status.version !== SPACE_SCHEMA_VERSION)
        throw new Error('Space schema upgrade required.');
      db.pragma('journal_mode = WAL');
      db.pragma('synchronous = FULL');
      return db;
    } catch (error) {
      db.close();
      throw error;
    }
  }
}
