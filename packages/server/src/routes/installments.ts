import type { FastifyInstance, FastifyRequest } from 'fastify';
import type { Db } from '../db/index.js';
import { requireUserId } from '../plugins/auth.js';
import { InstallmentService } from '../services/installment-service.js';
import type { TenantContextManager } from '../tenancy/context.js';

export async function registerInstallmentRoutes(app: FastifyInstance, options: {
  db: Db; tenants?: TenantContextManager | undefined; now?: (() => number) | undefined;
}) {
  const service = (request: FastifyRequest) => new InstallmentService(
    options.tenants?.forRequest(request).db ?? options.db, requireUserId(request), options.now,
  );
  app.get('/api/v1/installments', async (request, reply) =>
    reply.header('Cache-Control', 'no-store').send(service(request).list()));
  app.get<{ Querystring: Record<string, unknown> }>('/api/v1/installments/options', async (request, reply) =>
    reply.header('Cache-Control', 'no-store').send(service(request).options(request.query)));
  app.post('/api/v1/installments', async (request, reply) =>
    reply.status(201).send(service(request).post(request.body)));
  app.post<{ Params: { id: string } }>('/api/v1/installments/:id/actions', async (request, reply) =>
    reply.status(201).send(service(request).post(request.body, request.params.id)));
}
