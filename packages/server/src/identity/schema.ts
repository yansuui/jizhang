import type { Db } from '../db/index.js';

export const IDENTITY_SCHEMA_VERSION = 2;

/** Identity schema has its own journal; never run ledger migrations against this file. */
const INITIAL_SCHEMA = `
CREATE TABLE users (
  id TEXT PRIMARY KEY,
  username TEXT NOT NULL UNIQUE,
  password_hash TEXT NOT NULL,
  role TEXT NOT NULL DEFAULT 'member' CHECK (role IN ('admin', 'member')),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'disabled')),
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);
CREATE TABLE sessions (
  token_hash TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);
CREATE INDEX idx_sessions_user ON sessions(user_id);
CREATE INDEX idx_sessions_expires ON sessions(expires_at);
CREATE TABLE ledger_bindings (
  user_id TEXT PRIMARY KEY REFERENCES users(id),
  storage_key TEXT NOT NULL UNIQUE,
  created_at INTEGER NOT NULL
);
CREATE TABLE identity_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE invitations (
  id TEXT PRIMARY KEY,
  code_hash TEXT NOT NULL UNIQUE,
  created_by TEXT NOT NULL REFERENCES users(id),
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  revoked_at INTEGER,
  used_at INTEGER,
  used_by TEXT REFERENCES users(id)
);
CREATE INDEX idx_invitations_created ON invitations(created_at DESC);
CREATE TABLE ledger_provisions (user_id TEXT PRIMARY KEY, created_at INTEGER NOT NULL);
CREATE TABLE cutout_job_owners (
  job_id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL REFERENCES users(id),
  created_at INTEGER NOT NULL
);
`;

// Directory entries survive lost responses. Candidates only locate a ledger,
// never authorize access or change the account's personal binding.
const SPACE_DIRECTORY = `
CREATE TABLE space_directory (
  space_id TEXT PRIMARY KEY NOT NULL,
  creator_id TEXT NOT NULL REFERENCES users(id),
  operation_id TEXT NOT NULL,
  name TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  state TEXT NOT NULL CHECK (state IN ('creating', 'ready')),
  indexed_revision INTEGER NOT NULL DEFAULT 0 CHECK (indexed_revision >= 0),
  UNIQUE (creator_id, operation_id)
);
CREATE TABLE space_candidates (
  user_id TEXT NOT NULL REFERENCES users(id),
  space_id TEXT NOT NULL REFERENCES space_directory(space_id),
  PRIMARY KEY (user_id, space_id)
);
CREATE INDEX space_candidates_by_space ON space_candidates(space_id);
`;

export function identitySchemaVersion(db: Db): number {
  const versions = db
    .prepare('SELECT version FROM identity_migrations ORDER BY version')
    .pluck()
    .all();
  if (
    versions.length > IDENTITY_SCHEMA_VERSION ||
    versions.some((v) => Number(v) > IDENTITY_SCHEMA_VERSION)
  ) {
    throw new Error(
      'Identity schema was created by a newer server. Restore the matching server version.',
    );
  }
  if (versions.some((v, index) => v !== index + 1))
    throw new Error('Identity schema migration history is incomplete.');
  const tables = db
    .prepare(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('space_directory', 'space_candidates')",
    )
    .all();
  if (tables.length !== (versions.length >= 2 ? 2 : 0))
    throw new Error('Identity schema and space directory tables disagree.');
  return versions.length;
}

export function initializeIdentitySchema(db: Db): void {
  if (
    db
      .prepare("SELECT 1 FROM sqlite_master WHERE name IN ('schema_migrations', 'space_meta')")
      .get()
  )
    throw new Error('A ledger cannot be opened as an identity database.');
  db.exec(
    'CREATE TABLE IF NOT EXISTS identity_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL)',
  );
  const current = identitySchemaVersion(db);
  const migrations = [INITIAL_SCHEMA, SPACE_DIRECTORY];
  for (const [index, sql] of migrations.entries()) {
    if (index < current) continue;
    db.transaction(() => {
      db.exec(sql);
      db.prepare('INSERT INTO identity_migrations(version, applied_at) VALUES (?, ?)').run(
        index + 1,
        Date.now(),
      );
    }).immediate();
  }
  // Use the existing metadata journal. Install on existing version-2 stores too.
  // A crash in the cross-file sweep must not allow old access to be reactivated.
  db.exec(`
    CREATE TRIGGER IF NOT EXISTS disable_space_account AFTER UPDATE OF status ON users
    WHEN OLD.status = 'active' AND NEW.status = 'disabled' BEGIN
      DELETE FROM sessions WHERE user_id = NEW.id;
      INSERT OR IGNORE INTO identity_metadata(key, value) VALUES ('revoke:' || NEW.id, 'pending');
    END;
    CREATE TRIGGER IF NOT EXISTS wait_for_space_revocations BEFORE UPDATE OF status ON users
    WHEN NEW.status = 'active' AND EXISTS (SELECT 1 FROM identity_metadata WHERE key = 'revoke:' || NEW.id)
    BEGIN SELECT RAISE(ABORT, 'Incomplete space revocation'); END;
  `);
}
