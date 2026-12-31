import { randomUUID } from 'node:crypto';
import { initializeDatabase, type Db } from '../db/index.js';
import { MIGRATIONS } from '../db/migrate.js';
import { AI_PROVIDER_SETTING_KEY } from '../services/ai-types.js';
import { isFinancialOperationId } from '../services/financial-operation-store.js';

export const SPACE_ID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

export interface SpaceRecord {
  space_id: string;
  creator_id: string;
  operation_id: string;
  name: string;
  created_at: number;
  state: 'creating' | 'ready';
  indexed_revision: number;
}

export function spaceFile(id: string): string {
  if (!SPACE_ID.test(id)) throw new Error('Invalid space identifier.');
  return `spaces/${id}/jizhang.db`;
}

// Only new shared ledgers receive this schema. The ordinary ledger migration
// journal stays independent of the space schema version.
const SPACE_SCHEMA = `
CREATE TABLE space_meta (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  version INTEGER NOT NULL,
  space_id TEXT NOT NULL,
  name TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('active', 'frozen', 'archived')),
  index_revision INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE space_members (
  user_id TEXT PRIMARY KEY NOT NULL,
  grant_id TEXT UNIQUE NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('owner', 'editor', 'viewer'))
);
CREATE UNIQUE INDEX one_owner ON space_members(role) WHERE role = 'owner';

CREATE TABLE space_invites (
  id TEXT PRIMARY KEY NOT NULL,
  issuer_grant_id TEXT NOT NULL,
  recipient_id TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('editor', 'viewer')),
  expires_at INTEGER NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('pending', 'accepted', 'revoked', 'declined', 'expired'))
);
CREATE UNIQUE INDEX pending_recipient ON space_invites(recipient_id) WHERE state = 'pending';
CREATE TABLE space_transfers (
  id TEXT PRIMARY KEY NOT NULL,
  owner_grant_id TEXT NOT NULL,
  recipient_grant_id TEXT NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('pending', 'accepted', 'revoked', 'declined'))
);
CREATE UNIQUE INDEX pending_transfer ON space_transfers(state) WHERE state = 'pending';

CREATE TABLE space_audit (
  seq INTEGER PRIMARY KEY,
  created_at INTEGER NOT NULL,
  actor_id TEXT,
  grant_id TEXT,
  event TEXT NOT NULL,
  resource_id TEXT NOT NULL,
  role TEXT,
  operation_id TEXT UNIQUE
);
CREATE TRIGGER space_audit_no_update BEFORE UPDATE ON space_audit
  BEGIN SELECT RAISE(ABORT, 'Space audit is append-only'); END;
CREATE TRIGGER space_audit_no_delete BEFORE DELETE ON space_audit
  BEGIN SELECT RAISE(ABORT, 'Space audit is append-only'); END;
`;

// A durable revision coalesces index changes. Rebuilding the complete projection
// at that revision also removes stale hints after a crash between the two commits.
function installIndexTriggers(db: Db): void {
  for (const table of ['space_members', 'space_invites', 'space_meta']) {
    const actions = table === 'space_meta' ? ['UPDATE OF state'] : ['INSERT', 'UPDATE', 'DELETE'];
    for (const action of actions) {
      db.exec(`CREATE TRIGGER ${table}_index_${action.split(' ')[0]} AFTER ${action} ON ${table}
        BEGIN UPDATE space_meta SET index_revision = index_revision + 1; END`);
    }
  }
}

export function initializeSpace(db: Db, record: SpaceRecord, afterSeed?: () => void): void {
  // Nested ledger migrations and seeding use savepoints. Even a crash during
  // seeding leaves either an empty reserved file or the complete, identified DB.
  db.transaction(() => {
    initializeDatabase(db, null);
    afterSeed?.();
    db.exec(SPACE_SCHEMA);
    installIndexTriggers(db);
    const grantId = randomUUID();
    db.prepare(
      `INSERT INTO space_meta(singleton, version, space_id, name, state)
      VALUES (1, 1, ?, ?, 'active')`,
    ).run(record.space_id, record.name);
    db.prepare("INSERT INTO space_members VALUES (?, ?, 'owner')").run(record.creator_id, grantId);
    db.prepare(
      `INSERT INTO space_audit
      (created_at, actor_id, grant_id, event, resource_id, role, operation_id)
      VALUES (?, ?, ?, 'created', ?, 'owner', ?)`,
    ).run(record.created_at, record.creator_id, grantId, record.space_id, record.operation_id);
  }).immediate();
}

export interface SpaceStatus {
  state: 'active' | 'frozen' | 'archived';
  index_revision: number;
  originalGrant: string;
}

export function verifySpace(
  db: Db,
  record: SpaceRecord,
  activeUser: (id: string) => boolean,
): SpaceStatus {
  const tables = new Set(
    db.prepare("SELECT name FROM sqlite_master WHERE type = 'table'").pluck().all(),
  );
  for (const name of [
    'space_meta',
    'space_members',
    'space_invites',
    'space_transfers',
    'space_audit',
    'accounts',
    'categories',
    'transactions',
    'financial_operations',
  ]) {
    if (!tables.has(name)) throw new Error(`Missing required space table: ${name}.`);
  }
  if (
    db
      .prepare(
        `SELECT 1 FROM users UNION ALL SELECT 1 FROM sessions
    UNION ALL SELECT 1 FROM settings WHERE key = ? LIMIT 1`,
      )
      .get(AI_PROVIDER_SETTING_KEY)
  )
    throw new Error('Unexpected personal configuration in shared space.');
  const versions = db
    .prepare('SELECT version FROM schema_migrations ORDER BY version')
    .pluck()
    .all();
  if (
    versions.length !== MIGRATIONS.length ||
    versions.some((v, i) => v !== MIGRATIONS[i]?.version)
  )
    throw new Error('Unsupported space ledger migration history.');
  const meta = db
    .prepare(
      `SELECT m.state, m.index_revision, a.grant_id AS originalGrant
    FROM space_meta m JOIN space_audit a ON a.resource_id = m.space_id
    WHERE m.singleton = 1 AND m.version = 1 AND m.space_id = ? AND m.name = ?
    AND a.seq = 1 AND a.event = 'created' AND a.role = 'owner'
    AND a.actor_id = ? AND a.operation_id = ? AND a.created_at = ?`,
    )
    .get(
      record.space_id,
      record.name,
      record.creator_id,
      record.operation_id,
      record.created_at,
    ) as SpaceStatus | undefined;
  if (
    !meta ||
    !SPACE_ID.test(meta.originalGrant) ||
    !isFinancialOperationId(record.operation_id) ||
    !Number.isSafeInteger(record.indexed_revision) ||
    record.indexed_revision < 0 ||
    !Number.isSafeInteger(meta.index_revision) ||
    meta.index_revision < record.indexed_revision
  )
    throw new Error('Space identity or revision does not match its directory entry.');

  const members = db.prepare('SELECT user_id, grant_id, role FROM space_members').all() as {
    user_id: string;
    grant_id: string;
    role: string;
  }[];
  const owners = members.filter((member) => member.role === 'owner');
  if (meta.state === 'active' ? owners.length !== 1 : members.length !== 0)
    throw new Error('Invalid space ownership or inactive grants.');
  for (const member of members) {
    if (!activeUser(member.user_id) || !SPACE_ID.test(member.grant_id))
      throw new Error('Invalid space member identity or grant.');
  }
  const invites = db
    .prepare("SELECT recipient_id, issuer_grant_id FROM space_invites WHERE state = 'pending'")
    .all() as { recipient_id: string; issuer_grant_id: string }[];
  const memberIds = new Set(members.map((member) => member.user_id));
  for (const invite of invites) {
    if (
      invite.issuer_grant_id !== owners[0]?.grant_id ||
      !activeUser(invite.recipient_id) ||
      memberIds.has(invite.recipient_id)
    )
      throw new Error('Invalid pending space invitation.');
  }
  if (
    db
      .prepare(
        `SELECT 1 FROM space_transfers t WHERE state = 'pending' AND (
    NOT EXISTS (SELECT 1 FROM space_members WHERE role = 'owner' AND grant_id = t.owner_grant_id)
    OR NOT EXISTS (SELECT 1 FROM space_members WHERE role <> 'owner' AND grant_id = t.recipient_grant_id)
  )`,
      )
      .get()
  )
    throw new Error('Invalid pending ownership transfer.');
  return meta;
}

export function freezeRestoredSpace(db: Db, spaceId: string, now: number): void {
  db.transaction(() => {
    // Preserve historical attribution, including the last owner, without leaving
    // a usable grant or a pending proposal from an earlier point in time.
    db.prepare(
      `INSERT INTO space_audit(created_at, grant_id, event, resource_id, role)
      SELECT ?, grant_id, 'restore-revoke', user_id, role FROM space_members ORDER BY user_id`,
    ).run(now);
    db.exec(`
      UPDATE space_meta SET state = 'frozen' WHERE state = 'active';
      DELETE FROM space_members;
      UPDATE space_invites SET state = 'revoked' WHERE state = 'pending';
      UPDATE space_transfers SET state = 'revoked' WHERE state = 'pending';
    `);
    db.prepare(
      `INSERT INTO space_audit(created_at, event, resource_id)
      VALUES (?, 'restored', ?)`,
    ).run(now, spaceId);
  }).immediate();
}
