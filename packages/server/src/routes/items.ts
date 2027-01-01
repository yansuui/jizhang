import { createRouteServices, type TenantContextManager } from '../tenancy/context.js';
/** Authenticated item inventory and photo routes. */
import type { FastifyInstance, FastifyReply, FastifyRequest } from 'fastify';
import type { Db } from '../db/index.js';
import { requireUserId } from '../plugins/auth.js';
import { ItemService } from '../services/item-service.js';
import { ConflictError, NotFoundError, ValidationError } from '../services/transaction-service.js';

export interface ItemRoutesOptions {
  readonly actorId?: string | undefined;
  readonly tenants?: TenantContextManager | undefined;
  readonly db: Db;
  readonly now?: (() => number) | undefined;
}

interface ItemParams {
  readonly id: string;
}

interface ItemListQuery {
  readonly status?: unknown;
  readonly category?: unknown;
  readonly q?: unknown;
  readonly limit?: unknown;
  readonly offset?: unknown;
}

export async function registerItemRoutes(
  app: FastifyInstance,
  options: ItemRoutesOptions,
): Promise<void> {
  const getServices = createRouteServices(app, options, (scope) => ({
    service: new ItemService(scope.db, scope),
  }));

  function writer(request: FastifyRequest) {
    const input = request.body;
    if (
      input &&
      typeof input === 'object' &&
      'expectedUserId' in input &&
      input.expectedUserId !== requireUserId(request)
    ) {
      throw new ConflictError('账号已变化，请重新打开物品清单。');
    }
    return getServices(request).service;
  }

  app.get(
    '/api/v1/items',
    async (request: FastifyRequest<{ Querystring: ItemListQuery }>, reply) => {
      const { service } = getServices(request);
      return reply.send(service.list(request.query));
    },
  );

  app.get('/api/v1/items/summary', async (request: FastifyRequest, reply) => {
    const { service } = getServices(request);
    return reply.send({ ...service.summary(), costVersion: 1, userId: requireUserId(request) });
  });

  app.get('/api/v1/items/:id', async (request: FastifyRequest<{ Params: ItemParams }>, reply) => {
    const { service } = getServices(request);
    return reply.send(service.getByIdOrThrow(request.params.id));
  });

  app.post('/api/v1/items', async (request: FastifyRequest, reply) => {
    const item = writer(request).create(request.body, requireUserId(request));
    return reply.status(201).send(item);
  });

  app.patch('/api/v1/items/:id', async (request: FastifyRequest<{ Params: ItemParams }>, reply) => {
    return reply.send(writer(request).update(request.params.id, request.body));
  });

  app.put(
    '/api/v1/items/:id/cost',
    async (request: FastifyRequest<{ Params: ItemParams }>, reply) => {
      return reply.send(writer(request).setCost(request.params.id, request.body));
    },
  );

  app.delete(
    '/api/v1/items/:id',
    async (request: FastifyRequest<{ Params: ItemParams }>, reply) => {
      const { service } = getServices(request);
      service.remove(request.params.id);
      return reply.status(204).send();
    },
  );

  app.post(
    '/api/v1/items/:id/sell',
    async (request: FastifyRequest<{ Params: ItemParams }>, reply) => {
      return reply.send(writer(request).sell(request.params.id, request.body));
    },
  );

  app.post(
    '/api/v1/items/:id/retire',
    async (request: FastifyRequest<{ Params: ItemParams }>, reply) => {
      return reply.send(writer(request).retire(request.params.id, request.body));
    },
  );

  app.put(
    '/api/v1/items/:id/photo',
    async (request: FastifyRequest<{ Params: ItemParams }>, reply) => {
      const { service } = getServices(request);
      const contentType = request.headers['content-type']?.split(';', 1)[0]?.toLowerCase() ?? '';
      const body: unknown = request.body;
      if (
        contentType !== 'image/jpeg' &&
        contentType !== 'image/png' &&
        contentType !== 'image/webp'
      ) {
        throw new ValidationError('图片格式必须为 JPEG、PNG 或 WebP。');
      }
      if (!Buffer.isBuffer(body)) throw new ValidationError('请发送图片二进制内容。');
      service.putPhoto(request.params.id, contentType, body);
      return reply.status(204).send();
    },
  );

  app.get(
    '/api/v1/items/:id/photo',
    async (request: FastifyRequest<{ Params: ItemParams }>, reply: FastifyReply) => {
      const { service } = getServices(request);
      const photo = service.getPhoto(request.params.id);
      if (photo === undefined) throw new NotFoundError('物品图片不存在。');
      return reply
        .header('Content-Type', photo.mimeType)
        .header('Content-Disposition', 'inline')
        .header('X-Content-Type-Options', 'nosniff')
        .send(photo.bytes);
    },
  );

  app.delete(
    '/api/v1/items/:id/photo',
    async (request: FastifyRequest<{ Params: ItemParams }>, reply) => {
      const { service } = getServices(request);
      service.removePhoto(request.params.id);
      return reply.status(204).send();
    },
  );
}
