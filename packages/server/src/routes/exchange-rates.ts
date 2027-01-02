import type { FastifyInstance, FastifyRequest } from 'fastify';
import type { Db } from '../db/index.js';
import { requireUserId } from '../plugins/auth.js';
import { ExchangeRateService } from '../services/exchange-rate-service.js';
import { ValidationError } from '../services/transaction-errors.js';
import type { TenantContextManager } from '../tenancy/context.js';

export async function registerExchangeRateRoutes(
  app: FastifyInstance,
  options: {
    db: Db;
    tenants?: TenantContextManager;
    now?: () => number;
  },
) {
  const service = (request: FastifyRequest) => {
    if (Object.keys(request.query as object).length)
      throw new ValidationError('汇率接口不接受查询参数。');
    return new ExchangeRateService(
      options.tenants?.forRequest(request).db ?? options.db,
      requireUserId(request),
      options.now,
    );
  };
  const path = '/api/v1/exchange-rates';
  app.get(path, async (request, reply) =>
    reply.header('Cache-Control', 'no-store').send(service(request).options()),
  );
  app.post(path + '/preview', async (request, reply) =>
    reply.header('Cache-Control', 'no-store').send(service(request).preview(request.body)),
  );
  app.post(path, async (request, reply) =>
    reply.header('Cache-Control', 'no-store').status(201).send(service(request).save(request.body)),
  );
}
