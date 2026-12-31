import type { FastifyInstance, FastifyRequest } from 'fastify';
import type { Db } from '../db/index.js';
import { requireUserId } from '../plugins/auth.js';
import { LoanService } from '../services/loan-service.js';
import type { TenantContextManager } from '../tenancy/context.js';

export async function registerLoanRoutes(app: FastifyInstance, options: {
  db: Db; tenants?: TenantContextManager | undefined; now?: (() => number) | undefined;
}) {
  const service = (request: FastifyRequest) => new LoanService(
    options.tenants?.forRequest(request).db ?? options.db, requireUserId(request), options.now,
  );
  app.get('/api/v1/loans', async (request, reply) =>
    reply.header('Cache-Control', 'no-store').send(service(request).list()));
  app.post('/api/v1/loans', async (request, reply) =>
    reply.status(201).send(service(request).post(request.body)));
  app.post<{ Params: { id: string } }>('/api/v1/loans/:id/repayments', async (request, reply) =>
    reply.status(201).send(service(request).post(request.body, request.params.id)));
}
