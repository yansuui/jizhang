import { createRouteServices, type TenantContextManager } from '../tenancy/context.js';
/**
 * Master-data routes: categories, accounts and the derived tag vocabulary.
 *
 *   GET    /api/v1/categories            list (`?type=0|1&includeDeleted=true`)
 *   POST   /api/v1/categories            create
 *   PATCH  /api/v1/categories/:id        rename / re-icon / recolour / reorder
 *   DELETE /api/v1/categories/:id        soft delete (builtins refuse)
 *   POST   /api/v1/categories/:id/move   `{dir:-1|1}` swap with the neighbour
 *   GET    /api/v1/accounts              list (`?includeDeleted=true`)
 *   GET    /api/v1/accounts/balances     every live account's balance + the total
 *   GET    /api/v1/accounts/credit-cards  current statements and reminders, optional accountId
 *   PUT    /api/v1/accounts/:id/credit-card  versioned statement and reminder preferences
 *   POST   /api/v1/accounts              create
 *   PATCH  /api/v1/accounts/:id          edit
 *   POST   /api/v1/accounts/:id/status   suspend or resume without removing history or balances
 *   GET    /api/v1/accounts/:id/reconciliation             read balance checks and adjustments
 *   POST   /api/v1/accounts/:id/reconciliation             record counted balance difference
 *   POST   /api/v1/accounts/:id/reconciliation/:adjustmentId/reverse  reverse a correction
 *   DELETE /api/v1/accounts/:id          soft delete (builtin + last-one refuse)
 *   POST   /api/v1/accounts/:id/move     `{dir:-1|1}`
 *   GET    /api/v1/tags                  vocabulary with usage counts
 *   PATCH  /api/v1/tags                  `{from,to}` rename everywhere
 *   DELETE /api/v1/tags/:name            remove everywhere
 *
 * Registered inside the auth module, so the guard covers all of it.
 */
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import type { Db } from '../db/index.js';
import { CreditCardService } from '../services/credit-card-service.js';
import { AccountBalanceService } from '../services/account-balance-service.js';
import { NetAssetHistoryService } from '../services/net-asset-history-service.js';
import { AccountReconciliationService } from '../services/account-reconciliation-service.js';
import {
  CATEGORY_TYPE_EXPENSE,
  CATEGORY_TYPE_INCOME,
  MasterDataService,
} from '../services/master-data-service.js';
import { ValidationError } from '../services/transaction-service.js';

interface IdParams {
  id?: string;
  adjustmentId?: string;
}

function requireId(request: FastifyRequest): string {
  const id = (request.params as IdParams).id;
  if (typeof id !== 'string' || id.trim() === '') {
    throw new ValidationError('An id is required.');
  }
  return id;
}

function optionalType(query: Record<string, unknown>): number | undefined {
  const raw = query['type'];
  if (raw === undefined || raw === '') return undefined;
  const parsed = Number(raw);
  if (parsed !== CATEGORY_TYPE_EXPENSE && parsed !== CATEGORY_TYPE_INCOME) {
    throw new ValidationError('type must be 0 (expense) or 1 (income).');
  }
  return parsed;
}

function optionalIncludeDeleted(query: Record<string, unknown>): boolean {
  const raw = query['includeDeleted'];
  if (raw === undefined || raw === '') return false;
  if (raw === 'true' || raw === '1') return true;
  if (raw === 'false' || raw === '0') return false;
  throw new ValidationError('includeDeleted must be true or false.');
}

/** `{dir:-1|1}` from a move request. */
function requireDirection(body: Record<string, unknown>): -1 | 1 {
  const raw = body['dir'];
  if (raw !== -1 && raw !== 1) {
    throw new ValidationError('dir must be -1 (up) or 1 (down).');
  }
  return raw;
}

export interface MasterDataRoutesOptions {
  readonly tenants?: TenantContextManager | undefined;
  readonly db: Db;
  readonly now?: (() => number) | undefined;
}

export async function registerMasterDataRoutes(
  app: FastifyInstance,
  options: MasterDataRoutesOptions,
): Promise<void> {
  const getServices = createRouteServices(app, options, (options, _lifecycle) => {
    const service = new MasterDataService(options.db, options);
    const balances = new AccountBalanceService(options.db);
    const reconciliation = new AccountReconciliationService(options.db, options);

    // ── categories ────────────────────────────────────────────────────────────

    const history = new NetAssetHistoryService(options.db, options);
    const cards = new CreditCardService(options.db, options);
    return { service, balances, reconciliation, history, cards, options };
  });

  app.get('/api/v1/categories', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const query = (request.query ?? {}) as Record<string, unknown>;
    const type = optionalType(query);
    return reply.send({ items: service.listCategories(type, optionalIncludeDeleted(query)) });
  });

  app.post('/api/v1/categories', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const created = service.createCategory((request.body ?? {}) as Record<string, unknown>);
    return reply.status(201).send(created);
  });

  app.patch('/api/v1/categories/:id', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const updated = service.updateCategory(
      requireId(request),
      (request.body ?? {}) as Record<string, unknown>,
    );
    return reply.send(updated);
  });

  app.delete('/api/v1/categories/:id', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    service.deleteCategory(requireId(request));
    return reply.status(204).send();
  });

  app.post('/api/v1/categories/:id/move', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const dir = requireDirection((request.body ?? {}) as Record<string, unknown>);
    return reply.send({ items: service.moveCategory(requireId(request), dir) });
  });

  // ── accounts ──────────────────────────────────────────────────────────────
  app.get('/api/v1/accounts', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const query = (request.query ?? {}) as Record<string, unknown>;
    return reply.send({ items: service.listAccounts(optionalIncludeDeleted(query)) });
  });

  // A separate endpoint rather than extra fields on the list above: the account list is
  // master data (stable, cached for the session by the client) while a balance changes with
  // every bill. Folding them together would make one cached payload carry a number that goes
  // stale, which is exactly the staleness the balances store exists to avoid.
  //
  // The path sits beside `PATCH`/`DELETE /accounts/:id`; there is no `GET /accounts/:id`, so
  // the static segment is unambiguous.
  app.get('/api/v1/accounts/balances', async (_request: FastifyRequest, reply: FastifyReply) => {
      const { balances } = getServices(_request);
    return reply.send(balances.balances());
  });

  app.get('/api/v1/accounts/credit-cards', async (request, reply) => {
    const { cards } = getServices(request);
    return reply.send(cards.list((request.query ?? {}) as Record<string, unknown>));
  });

  app.put('/api/v1/accounts/:id/credit-card', async (request, reply) => {
    const { cards } = getServices(request);
    return reply.send(cards.save(requireId(request), (request.body ?? {}) as Record<string, unknown>));
  });

  app.get('/api/v1/accounts/net-asset-history', async (request: FastifyRequest, reply: FastifyReply) => {
    const { history } = getServices(request);
    return reply.send(history.get((request.query ?? {}) as Record<string, unknown>));
  });

  app.post('/api/v1/accounts', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const created = service.createAccount((request.body ?? {}) as Record<string, unknown>);
    return reply.status(201).send(created);
  });

  app.patch('/api/v1/accounts/:id', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const updated = service.updateAccount(
      requireId(request),
      (request.body ?? {}) as Record<string, unknown>,
    );
    return reply.send(updated);
  });

  app.post('/api/v1/accounts/:id/status', async (request: FastifyRequest, reply: FastifyReply) => {
    const { service } = getServices(request);
    const body = (request.body ?? {}) as Record<string, unknown>;
    return reply.send(service.setAccountDisabled(requireId(request), body['disabled'], body['expectedUpdatedAt']));
  });

  app.delete('/api/v1/accounts/:id', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    service.deleteAccount(requireId(request));
    return reply.status(204).send();
  });

  app.post('/api/v1/accounts/:id/move', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const dir = requireDirection((request.body ?? {}) as Record<string, unknown>);
    return reply.send({ items: service.moveAccount(requireId(request), dir) });
  });

  // ── additive stable tag hierarchy ───────────────────────────────────────
  app.get('/api/v1/tags/hierarchy', async (_request, reply) => {
      const { service } = getServices(_request);
      return reply.send({ items: service.listTagHierarchy() });
    });
  app.post('/api/v1/tags/hierarchy', async (request, reply) => {
      const { service } = getServices(request);
    const body = (request.body ?? {}) as Record<string, unknown>;
    return reply.status(201).send(service.createTag(body['name'], body['parentId']));
  });
  app.patch('/api/v1/tags/hierarchy/:id', async (request, reply) => {
      const { service } = getServices(request);
    return reply.send(service.updateTag(requireId(request), (request.body ?? {}) as { name?: unknown; parentId?: unknown }));
  });
  app.delete('/api/v1/tags/hierarchy/:id', async (request, reply) => {
      const { service } = getServices(request);
    service.deleteTagById(requireId(request));
    return reply.status(204).send();
  });

  // ── legacy flat tag API ──────────────────────────────────────────────────
  app.get('/api/v1/tags', async (_request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(_request);
    return reply.send({ items: service.listTags() });
  });

  app.patch('/api/v1/tags', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const body = (request.body ?? {}) as Record<string, unknown>;
    const from = body['from'];
    const to = body['to'];
    if (typeof from !== 'string' || typeof to !== 'string') {
      throw new ValidationError('Both "from" and "to" tag names are required.');
    }
    const result = service.renameTag(from, to);
    return reply.send({ ...result, items: service.listTags() });
  });

  app.delete('/api/v1/tags/:id', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const name = (request.params as IdParams).id;
    if (typeof name !== 'string' || name.trim() === '') {
      throw new ValidationError('A tag name is required.');
    }
    const result = service.deleteTag(name);
    return reply.send({ ...result, items: service.listTags() });
  });

  // ── impact preview: how many transactions reference a category/account ────
  app.get('/api/v1/categories/:id/usage', async (request: FastifyRequest, reply: FastifyReply) => {
      const { service } = getServices(request);
    const id = requireId(request);
    service.getCategoryOrThrow(id);
    return reply.send({ transactions: service.countTransactionsForCategory(id) });
  });

  app.get('/api/v1/accounts/:id/usage', async (request: FastifyRequest, reply: FastifyReply) => {
    const { service } = getServices(request);
    return reply.send(service.accountUsage(requireId(request)));
  });

  app.get('/api/v1/accounts/:id/reconciliation', async (request: FastifyRequest, reply: FastifyReply) => {
    const { reconciliation } = getServices(request);
    return reply.send(reconciliation.list(requireId(request)));
  });

  app.post('/api/v1/accounts/:id/reconciliation', async (request: FastifyRequest, reply: FastifyReply) => {
    const { reconciliation } = getServices(request);
    const adjustment = reconciliation.create(requireId(request), (request.body ?? {}) as Record<string, unknown>);
    return reply.status(201).send(adjustment);
  });

  app.post('/api/v1/accounts/:id/reconciliation/:adjustmentId/reverse', async (request: FastifyRequest, reply: FastifyReply) => {
    const { reconciliation } = getServices(request);
    const params = request.params as IdParams;
    if (typeof params.adjustmentId !== 'string' || params.adjustmentId.trim() === '') {
      throw new ValidationError('An adjustment id is required.');
    }
    const adjustment = reconciliation.reverse(
      requireId(request),
      params.adjustmentId,
      (request.body ?? {}) as Record<string, unknown>,
    );
    return reply.send(adjustment);
  });
}
