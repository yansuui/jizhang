import type { FastifyInstance, FastifyRequest } from 'fastify';
import type { Db } from '../db/index.js';
import { requireUserId } from '../plugins/auth.js';
import { SpendingAlertsService } from '../services/spending-alerts-service.js';
import { ValidationError } from '../services/transaction-errors.js';
import type { TenantContextManager } from '../tenancy/context.js';

export async function registerSpendingAlertsRoutes(app: FastifyInstance, options: {
  db: Db; tenants?: TenantContextManager | undefined; now?: (() => number) | undefined;
}) {
  const service = (request: FastifyRequest) => new SpendingAlertsService(
    options.tenants?.forRequest(request).db ?? options.db, requireUserId(request), options.now,
  );
  app.get<{ Querystring: Record<string, unknown> }>('/api/v1/spending-alerts', async (request, reply) =>
    reply.header('Cache-Control', 'no-store').send(service(request).list(request.query)));
  for (const action of ['settings', 'ignore'] as const) {
    app.put<{ Querystring: Record<string, unknown> }>('/api/v1/spending-alerts/' + action, async (request, reply) => {
      if (Object.keys(request.query).length) throw new ValidationError('请在请求正文中提交提醒设置。');
      return reply.header('Cache-Control', 'no-store').send(service(request).change(action, request.body));
    });
  }
}
