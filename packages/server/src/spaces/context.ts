import type { FastifyReply, FastifyRequest } from 'fastify';
import type { Db } from '../db/index.js';
import type { IdentityStore } from '../identity/store.js';
import { requireUserId, UnauthorizedError, type AuthedRequest } from '../plugins/auth.js';
import { missing, SpaceError, type SpaceActor } from './access.js';
import { SPACE_ID, SPACE_SCHEMA_VERSION, verifySpace } from './ledger.js';
import { spaceFileIdentity } from './store.js';

/** Recheck even a previously authenticated request after waiting for a lock. */
export function currentUser(identity: IdentityStore, request: FastifyRequest): string {
  const id = requireUserId(request);
  const token = (request as AuthedRequest).sessionToken;
  if (!token || identity.authService.resolveSession(token)?.userId !== id)
    throw new UnauthorizedError();
  return id;
}

// This is the entire cached state. User, active grant, role, and services with
// a fixed actor are deliberately scoped to a single authorized operation.
interface Connection {
  db: Db;
  file: string;
  schemaVersion?: number;
  refs: number;
}

export class SpaceRequest {
  constructor(
    private readonly identity: IdentityStore,
    private readonly request: FastifyRequest,
    readonly spaceId: string,
    private readonly connection: Connection,
    private readonly clock: () => number,
  ) {}

  run<T>(write: boolean, work: (ctx: SpaceActor, name: string) => T): T {
    const { db, file } = this.connection;
    const run = db.transaction(() => {
      if (spaceFileIdentity(db.name) !== file) throw new Error('Shared ledger file changed.');
      // Establish the read snapshot before resolving the live session. DDL
      // invalidates the structural verification performed for a cached handle.
      const schemaVersion = db.pragma('schema_version', { simple: true }) as number;
      const userId = currentUser(this.identity, this.request);
      const { spaceId } = this;
      const store = this.identity.spaces;
      const record = store.record(spaceId);
      if (this.connection.schemaVersion !== schemaVersion) {
        verifySpace(db, record, store.activeUser);
        this.connection.schemaVersion = schemaVersion;
      }
      const meta = db
        .prepare(
          `SELECT m.state, m.index_revision, u.user_id AS ownerId
        FROM space_meta m LEFT JOIN space_members u ON u.role='owner'
        WHERE m.singleton=1 AND m.space_id=? AND m.name=? AND m.version=?`,
        )
        .get(spaceId, record.name, SPACE_SCHEMA_VERSION) as
        { state: string; index_revision: number; ownerId: string | null } | undefined;
      if (!meta || meta.index_revision < record.indexed_revision)
        throw new Error('Shared ledger identity mismatch.');
      if (meta.state !== 'active') missing();
      if (!meta.ownerId) throw new Error('Active space has no owner.');
      if (!store.activeUser(meta.ownerId)) missing();
      return work(
        { db, userId, spaceId, now: this.clock(), activeUser: store.activeUser },
        record.name,
      );
    });
    return write ? run.immediate() : run();
  }

  change<T>(work: (ctx: SpaceActor) => T): T {
    const result = this.run(true, (ctx) => {
      const changed = work(ctx);
      const final = ctx.db
        .prepare(
          `SELECT state, (SELECT COUNT(*) FROM space_members WHERE role='owner') AS owners,
        (SELECT COUNT(*) FROM space_members) AS members FROM space_meta WHERE singleton=1`,
        )
        .get() as { state: string; owners: number; members: number };
      if (final.state === 'active' ? final.owners !== 1 : final.members !== 0)
        throw new Error('Invalid space ownership.');
      return changed;
    });
    this.identity.spaces.syncIndex(this.connection.db, this.spaceId);
    return result;
  }
}

export class SpacePool {
  private readonly connections = new Map<string, Connection>();
  private closing = false;
  constructor(
    private readonly identity: IdentityStore,
    private readonly clock: () => number,
    private readonly capacity = 16,
  ) {
    if (!Number.isSafeInteger(capacity) || capacity < 1)
      throw new Error('Invalid space context capacity.');
  }

  private borrow(request: FastifyRequest, spaceId: string) {
    if (!SPACE_ID.test(spaceId)) missing();
    if (this.closing) throw new SpaceError(503, 'SPACE_BUSY', 'The service is shutting down.');
    let connection = this.connections.get(spaceId);
    if (connection) this.connections.delete(spaceId);
    else {
      if (this.connections.size >= this.capacity) {
        const victim = Array.from(this.connections).find(([, c]) => c.refs === 0);
        if (!victim)
          throw new SpaceError(503, 'SPACE_BUSY', 'Shared ledgers are busy. Please try again.');
        victim[1].db.close();
        this.connections.delete(victim[0]);
      }
      const db = this.identity.spaces.openActiveLedger(spaceId);
      try {
        connection = { db, file: spaceFileIdentity(db.name), refs: 0 };
      } catch (error) {
        db.close();
        throw error;
      }
    }
    this.connections.set(spaceId, connection);
    connection.refs++;
    const release = () => {
      if (--connection.refs === 0 && this.closing) {
        connection.db.close();
        this.connections.delete(spaceId);
      }
    };
    return {
      scope: new SpaceRequest(this.identity, request, spaceId, connection, this.clock),
      release,
    };
  }

  /** Discovery reads at most one candidate at once, even with a one-slot pool. */
  inspect<T>(
    request: FastifyRequest,
    spaceId: string,
    read: (ctx: SpaceActor, name: string) => T,
  ): T {
    const { scope, release } = this.borrow(request, spaceId);
    try {
      return scope.run(false, read);
    } finally {
      release();
    }
  }

  async handle(
    request: FastifyRequest,
    reply: FastifyReply,
    spaceId: string,
    work: (scope: SpaceRequest) => unknown,
  ) {
    const { scope, release } = this.borrow(request, spaceId);
    let done = false;
    let ended = reply.raw.destroyed || reply.raw.writableFinished;
    const end = () => {
      reply.raw.off('finish', end);
      reply.raw.off('close', end);
      ended = true;
      if (done) release();
    };
    if (!ended) {
      reply.raw.once('finish', end);
      reply.raw.once('close', end);
    }
    try {
      return await work(scope);
    } finally {
      done = true;
      if (ended) release();
    }
  }

  close(): void {
    this.closing = true;
    for (const [id, c] of this.connections)
      if (c.refs === 0) {
        c.db.close();
        this.connections.delete(id);
      }
  }
}
