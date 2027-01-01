import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import type { IdentityStore } from '../identity/store.js';
import { requireFinancialOperationId } from '../services/financial-operation-store.js';
import {
  authorize,
  fields,
  invalid,
  missing,
  onlyFields,
  operation,
  runMemberOperation,
  spaceWrite,
  SpaceError,
  type Role,
  type SpaceActor,
  type SpaceContext,
  type SpaceWrite,
} from '../spaces/access.js';
import { currentUser, SpacePool, type SpaceRequest } from '../spaces/context.js';
import { auditPage, exportCsv } from '../spaces/exports.js';
import {
  authorizeSpaceAction,
  changeMember,
  invite,
  members,
  respondToInvite,
  revokeInvite,
  spaceAction,
} from '../spaces/membership.js';
import {
  accounts,
  categories,
  receipt,
  transactions,
  writeTransaction,
} from '../spaces/transactions.js';

const base = '/api/v1/spaces';
const prefix = base + '/:spaceId';
const identityOnly = { config: { ledgerScope: 'identity' as const } };
const shared = { config: { ledgerScope: 'space' as const } };

/** Return no metadata from the candidate directory alone. The same snapshot
 * verifies invitation expiry, absence of membership, and the issuing grant. */
function discover(ctx: SpaceActor, name: string) {
  const { db, userId, spaceId, now } = ctx;
  const member = db
    .prepare(
      `SELECT grant_id AS grantId, role,
      (SELECT id FROM space_transfers WHERE recipient_grant_id = grant_id AND state = 'pending') AS transferId
    FROM space_members WHERE user_id = ?`,
    )
    .get(userId) as { grantId: string; role: Role; transferId: string | null } | undefined;
  if (member) return { member: { spaceId, name, ...member } };
  const invite = db
    .prepare(
      `SELECT id AS invitationId, role, expires_at AS expiresAt FROM space_invites
    WHERE recipient_id = ? AND state = 'pending' AND expires_at > ?
      AND EXISTS (SELECT 1 FROM space_members WHERE role='owner' AND grant_id = issuer_grant_id)`,
    )
    .get(userId, now) as
    { invitationId: string; role: 'viewer' | 'editor'; expiresAt: number } | undefined;
  if (invite) return { invitation: { spaceId, name, ...invite } };
  return {};
}

export function registerSpaceRoutes(
  app: FastifyInstance,
  identity: IdentityStore,
  now: () => number = Date.now,
  capacity?: number,
) {
  const store = identity.spaces;
  const pool = new SpacePool(identity, now, capacity);
  app.addHook('onClose', async () => {
    pool.close();
  });

  async function attempt(request: FastifyRequest, fn: () => unknown) {
    try {
      store.finishRevocations();
      if (request.method !== 'GET' && request.method !== 'HEAD')
        onlyFields(fields(request.query), []);
      return await fn();
    } catch (error) {
      if (
        error instanceof Error &&
        'statusCode' in error &&
        typeof error.statusCode === 'number' &&
        error.statusCode < 500
      )
        throw error;
      request.log.error(
        {
          route: request.routeOptions.url,
          reason: error instanceof Error ? error.name : 'unknown',
        },
        'Shared storage unavailable',
      );
      if (error instanceof SpaceError) throw error;
      throw new SpaceError(
        503,
        'SPACE_UNAVAILABLE',
        'The shared ledger is temporarily unavailable.',
      );
    }
  }
  app.get(base, identityOnly, async (request) =>
    attempt(request, () => {
      onlyFields(fields(request.query), []);
      const userId = currentUser(identity, request);
      const spaces = [];
      const invitations = [];
      for (const id of store.candidates(userId)) {
        try {
          const item = pool.inspect(request, id, discover);
          if (item.member) spaces.push(item.member);
          if (item.invitation) invitations.push(item.invitation);
        } catch (error) {
          // A stale hint following archival, freezing, or removal grants no visibility.
          if (!(error instanceof SpaceError && error.statusCode === 404)) throw error;
        }
      }
      return { userId, spaces, invitations };
    }),
  );
  app.post(base, identityOnly, async (request, reply) =>
    attempt(request, () => {
      const userId = currentUser(identity, request);
      const input = fields(request.body);
      onlyFields(input, ['operationId', 'expectedUserId', 'name']);
      const { operationId } = operation(input, userId);
      const { name } = input;
      if (typeof name !== 'string') invalid();
      const spaceId = store.create(userId, operationId, name);
      const item = pool.inspect(request, spaceId, discover);
      if (item.member?.role !== 'owner') missing();
      reply.code(201);
      return { userId, ...item.member };
    }),
  );

  type Handler = (
    scope: SpaceRequest,
    request: FastifyRequest,
    reply: FastifyReply,
    id: string,
  ) => unknown;
  function scoped(handler: Handler) {
    return async (request: FastifyRequest, reply: FastifyReply) =>
      attempt(request, () => {
        const { spaceId, id } = request.params as { spaceId: string; id: string };
        return pool.handle(request, reply, spaceId, (scope) => handler(scope, request, reply, id));
      });
  }
  function read(
    path: string,
    access: 'read' | 'owner' | 'write',
    handler: (ctx: SpaceContext, query: Record<string, unknown>, id: string) => object,
    paged = false,
  ) {
    app.get(
      prefix + path,
      shared,
      scoped((scope, request, _reply, id) =>
        scope.run(false, (actor) => {
          const query = fields(request.query);
          const ctx = authorize(actor, query.grantId, access);
          if (!paged) onlyFields(query, ['grantId']);
          return {
            userId: ctx.userId,
            spaceId: ctx.spaceId,
            grantId: ctx.grantId,
            ...handler(ctx, query, id),
          };
        }),
      ),
    );
  }
  read('/members', 'owner', members);
  read('/accounts', 'read', accounts);
  read('/categories', 'read', categories);
  read('/transactions', 'read', transactions, true);
  read('/operations/:id', 'write', (ctx, _query, id) =>
    receipt(ctx, requireFinancialOperationId(id)),
  );
  read('/audit', 'owner', auditPage, true);

  function manage(
    path: string,
    commit: (ctx: SpaceContext, id: string, body: SpaceWrite) => object,
  ) {
    app.post(
      prefix + path,
      shared,
      scoped((scope, request, reply, id) =>
        scope.change((actor) => {
          const { userId, spaceId } = actor;
          const body = spaceWrite(request.body, userId, spaceId);
          const resource = base + '/' + spaceId + path.replace(':id', () => id);
          if (path === '/invitations/:id/actions' && body.action !== 'revoke') {
            if (body.invitationId !== id) invalid();
            if (
              !actor.db
                .prepare(
                  `SELECT 1 FROM space_invites WHERE id=? AND recipient_id=? AND state='pending' AND expires_at>?`,
                )
                .get(id, userId, actor.now)
            )
              missing();
            return {
              userId,
              spaceId,
              ...runMemberOperation(actor, resource, body, () => respondToInvite(actor, id, body)),
            };
          }
          const ctx = authorize(actor, body.grantId, path === '/actions' ? 'read' : 'owner');
          if (path === '/actions') authorizeSpaceAction(ctx, body);
          const result = runMemberOperation(ctx, resource, body, () => commit(ctx, id, body));
          if (path === '/invitations') reply.code(201);
          return { userId, spaceId, ...result };
        }),
      ),
    );
  }
  manage('/invitations', (ctx, _id, body) => invite(ctx, body));
  manage('/invitations/:id/actions', revokeInvite);
  manage('/members/:id/actions', changeMember);
  manage('/actions', (ctx, _id, body) => spaceAction(ctx, body));

  for (const method of ['POST', 'PATCH', 'DELETE'] as const) {
    app.route({
      method,
      url: prefix + '/transactions' + (method === 'POST' ? '' : '/:id'),
      ...shared,
      handler: scoped((scope, request, reply, id) => {
        const result = scope.run(true, (actor) => {
          const body = spaceWrite(request.body, actor.userId, actor.spaceId);
          const ctx = authorize(actor, body.grantId, method === 'POST' ? 'write' : 'owner');
          return writeTransaction(ctx, method, id, body);
        });
        reply.code(result.statusCode);
        return result.response;
      }),
    });
  }
  app.post(
    prefix + '/exports',
    shared,
    scoped(async (scope, request, reply) => {
      const body = spaceWrite(request.body, currentUser(identity, request), scope.spaceId);
      await exportCsv(reply, body, (work) =>
        scope.run(true, (actor) => work(authorize(actor, body.grantId, 'owner'))),
      );
    }),
  );
}
