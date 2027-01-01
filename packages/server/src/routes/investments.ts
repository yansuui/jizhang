import type { FastifyInstance, FastifyRequest } from 'fastify';
import type { Db } from '../db/index.js';
import { requireUserId } from '../plugins/auth.js';
import { InvestmentService } from '../services/investment-service.js';
import type { TenantContextManager } from '../tenancy/context.js';

export async function registerInvestmentRoutes(
  app: FastifyInstance,
  options: {
    db: Db;
    tenants?: TenantContextManager | undefined;
    now?: (() => number) | undefined;
  },
) {
  const service = (request: FastifyRequest) =>
    new InvestmentService(
      options.tenants?.forRequest(request).db ?? options.db,
      requireUserId(request),
      options.now,
    );
  app.get('/api/v1/investments', async (request, reply) =>
    reply.header('Cache-Control', 'no-store').send(service(request).list()),
  );
  app.post('/api/v1/investments', async (request, reply) =>
    reply.header('Cache-Control', 'no-store').status(201).send(service(request).post(request.body)),
  );
}
