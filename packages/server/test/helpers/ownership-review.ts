/**
 * C2 design exercise only. A separate test database stands in for a live,
 * independent authority. Its identity, availability and protection against
 * rollback are assumptions, not properties of a local SQLite file.
 */
import { randomUUID } from 'node:crypto';
import type { Db } from '../../src/db/index.js';

export interface Owner {
  userId: string;
  grantId: string;
}

export type Change =
  | { kind: 'enable' | 'disable'; userId: string }
  | { kind: 'create'; spaceId: string; owner: Owner }
  | { kind: 'transfer'; spaceId: string; previous: Owner; owner: Owner }
  | { kind: 'revoke' | 'archive'; spaceId: string; previous: Owner }
  | { kind: 'restore' };

export interface ReviewScope {
  installationId: string;
  revision: number;
  restoreId: string;
  spaceId: string;
  userId: string;
}

export function initializeAuthority(db: Db, installationId: string) {
  db.exec(`
    CREATE TABLE authority (
      singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
      installation TEXT NOT NULL, revision INTEGER NOT NULL, pending TEXT, kind TEXT
    );
    CREATE TABLE history (
      revision INTEGER PRIMARY KEY, operation TEXT NOT NULL UNIQUE,
      change TEXT NOT NULL CHECK (json_valid(change))
    );
  `);
  db.prepare('INSERT INTO authority VALUES (1, ?, 0, NULL, NULL)').run(installationId);
}

// Reserve before changing the local store. An interrupted write must remain
// visible across restarts even if the last confirmed owner still matches.
export function reserve(db: Db, installationId: string, revision: number, kind: Change['kind']) {
  const operation = randomUUID();
  const result = db
    .prepare(
      `UPDATE authority SET pending = ?, kind = ?
     WHERE installation = ? AND revision = ? AND pending IS NULL`,
    )
    .run(operation, kind, installationId, revision);
  if (result.changes !== 1) throw new Error('Stale or busy authority');
  return operation;
}

// Only after independently reconciling the committed operation. No timeout
// can decide whether a write to a different database succeeded.
export function confirm(db: Db, operation: string, change: Change) {
  return db
    .transaction(() => {
      const revision = db
        .prepare(
          `UPDATE authority SET revision = revision + 1, pending = NULL, kind = NULL
       WHERE pending = ? AND kind = ? RETURNING revision`,
        )
        .pluck()
        .get(operation, change.kind) as number | undefined;
      if (!revision) throw new Error('Unmatched operation');
      db.prepare('INSERT INTO history VALUES (?, ?, ?)').run(
        revision,
        operation,
        JSON.stringify(change),
      );
      return revision;
    })
    .immediate();
}

function sameOwner(a: Owner | null | undefined, b: Owner) {
  return a?.userId === b.userId && a.grantId === b.grantId;
}

// Both outcomes leave access frozen. Matching historical facts can only
// identify whom a separate identity verification process would need to check.
export function review(db: Db | null, scope: ReviewScope, historical: Owner | null) {
  if (!db || !historical || scope.userId !== historical.userId) return 'blocked';
  return db.transaction(() => {
    const current = db
      .prepare(
        'SELECT 1 FROM authority WHERE installation = ? AND revision = ? AND pending IS NULL',
      )
      .get(scope.installationId, scope.revision);
    if (!current) return 'blocked';

    const accounts = new Set<string>();
    const owners = new Map<string, Owner | null>();
    const grants = new Set<string>();
    let revision = 0;
    let restoreId: string | undefined;
    const rows = db.prepare('SELECT * FROM history ORDER BY revision').iterate() as Iterable<{
      revision: number;
      operation: string;
      change: string;
    }>;
    for (const row of rows) {
      if (row.revision !== ++revision) return 'blocked';
      const event = JSON.parse(row.change) as Change;
      switch (event.kind) {
        case 'enable':
          if (accounts.has(event.userId)) return 'blocked';
          accounts.add(event.userId);
          break;
        case 'disable':
          if (!accounts.delete(event.userId)) return 'blocked';
          for (const [space, owner] of owners) {
            if (owner?.userId === event.userId) owners.set(space, null);
          }
          break;
        case 'create':
        case 'transfer': {
          if (event.kind === 'create') {
            if (owners.has(event.spaceId)) return 'blocked';
          } else if (
            !sameOwner(owners.get(event.spaceId), event.previous) ||
            event.previous.userId === event.owner.userId
          )
            return 'blocked';
          if (!accounts.has(event.owner.userId) || grants.has(event.owner.grantId))
            return 'blocked';
          grants.add(event.owner.grantId);
          owners.set(event.spaceId, event.owner);
          break;
        }
        case 'revoke':
        case 'archive':
          if (!sameOwner(owners.get(event.spaceId), event.previous)) return 'blocked';
          owners.set(event.spaceId, null);
          break;
        case 'restore':
          restoreId = row.operation;
          break;
        default:
          return 'blocked';
      }
    }
    return revision === scope.revision &&
      restoreId === scope.restoreId &&
      accounts.has(scope.userId) &&
      sameOwner(owners.get(scope.spaceId), historical)
      ? 'verify-identity'
      : 'blocked';
  })();
}
