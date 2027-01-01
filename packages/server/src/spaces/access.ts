import { createHash } from 'node:crypto';
import type { Db } from '../db/index.js';
import {
  hashFinancialOperation,
  requireFinancialOperationId,
} from '../services/financial-operation-store.js';
import { SPACE_ID } from './ledger.js';

export type Role = 'owner' | 'editor' | 'viewer';
export interface SpaceActor {
  readonly db: Db;
  readonly spaceId: string;
  readonly userId: string;
  readonly now: number;
  readonly activeUser: (id: string) => boolean;
}
export interface SpaceContext extends SpaceActor {
  readonly grantId: string;
  readonly role: Role;
}
export type SpaceWrite = Record<string, unknown> & {
  operationId: string;
  expectedUserId: string;
  spaceId: string;
};
export const WRITE_FIELDS = ['spaceId', 'grantId', 'operationId', 'expectedUserId'] as const;

export class SpaceError extends Error {
  constructor(
    readonly statusCode: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
    this.name = 'SpaceError';
  }
}
export function invalid(): never {
  throw new SpaceError(400, 'SPACE_INVALID', 'Invalid shared ledger request.');
}
export function forbidden(): never {
  throw new SpaceError(403, 'SPACE_FORBIDDEN', 'Your current role does not allow this action.');
}
export function missing(): never {
  throw new SpaceError(404, 'NOT_FOUND', 'Shared resource not found.');
}
export function conflict(): never {
  throw new SpaceError(
    409,
    'SPACE_CONFLICT',
    'The shared resource has changed. Refresh and try again.',
  );
}
export function onlyFields(input: Record<string, unknown>, allowed: readonly string[]): void {
  if (Object.keys(input).some((key) => !allowed.includes(key))) invalid();
}
export function fields(input: unknown): Record<string, unknown> {
  if (!input || typeof input !== 'object' || Array.isArray(input) || Buffer.isBuffer(input))
    invalid();
  return input as Record<string, unknown>;
}
export function operation(input: Record<string, unknown>, userId: string) {
  const { expectedUserId } = input;
  if (typeof expectedUserId !== 'string' || !expectedUserId) invalid();
  if (expectedUserId !== userId)
    throw new SpaceError(409, 'SPACE_USER_CHANGED', 'The signed-in account has changed.');
  return { expectedUserId, operationId: requireFinancialOperationId(input.operationId) };
}
export function spaceWrite(input: unknown, userId: string, spaceId: string): SpaceWrite {
  const body = fields(input);
  if (typeof body.spaceId !== 'string') invalid();
  if (body.spaceId !== spaceId)
    throw new SpaceError(409, 'SPACE_CHANGED', 'The selected shared ledger has changed.');
  return { ...body, ...operation(body, userId), spaceId };
}

/** Never cache this result. The caller must hold the snapshot or writer lock through the operation. */
export function authorize(
  actor: SpaceActor,
  grantId: unknown,
  access: 'read' | 'write' | 'owner',
): SpaceContext {
  const row = actor.db
    .prepare('SELECT grant_id AS grantId, role FROM space_members WHERE user_id = ?')
    .get(actor.userId) as Pick<SpaceContext, 'grantId' | 'role'> | undefined;
  if (!row) missing();
  if (typeof grantId !== 'string' || !grantId) invalid();
  if (row.grantId !== grantId)
    throw new SpaceError(
      409,
      'SPACE_GRANT_CHANGED',
      'Your membership has changed. Refresh the list of shared ledgers.',
    );
  if (!SPACE_ID.test(row.grantId)) throw new Error('Invalid space grant.');
  if (row.role !== 'owner' && (access === 'owner' || (access === 'write' && row.role !== 'editor')))
    forbidden();
  return { ...actor, ...row };
}

export function audit(
  ctx: SpaceActor,
  event: string,
  resourceId: string,
  operationId: string | null,
  grantId: string | null,
  role?: string | null,
): void {
  ctx.db
    .prepare(
      'INSERT INTO space_audit(created_at,actor_id,grant_id,event,resource_id,role,operation_id) VALUES (?,?,?,?,?,?,?)',
    )
    .run(ctx.now, ctx.userId, grantId, event, resourceId, role ?? null, operationId);
}

/** The resource, identity and grant are frozen into the fingerprint. Session and permission
 * checks must run first, including for a retry. No request body or ledger data is retained here. */
export function runMemberOperation(
  ctx: SpaceActor,
  resource: string,
  body: SpaceWrite,
  commit: () => object,
): object {
  const key = hashFinancialOperation('POST', resource, body);
  const previous = ctx.db
    .prepare(
      'SELECT a.actor_id, o.request_hash, o.result_json FROM space_audit a LEFT JOIN space_operations o USING (operation_id) WHERE a.operation_id = ?',
    )
    .get(body.operationId) as
    { actor_id: string; request_hash: string | null; result_json: string | null } | undefined;
  if (previous) {
    if (
      previous.actor_id !== ctx.userId ||
      previous.request_hash !== key ||
      previous.result_json === null
    )
      throw new SpaceError(
        409,
        'SPACE_OPERATION_MISMATCH',
        'The operation identifier has already been used.',
      );
    return JSON.parse(previous.result_json) as object;
  }
  const result = commit();
  ctx.db
    .prepare('INSERT INTO space_operations(operation_id,request_hash,result_json) VALUES (?,?,?)')
    .run(body.operationId, key, JSON.stringify(result));
  return result;
}

/** Cursors are consistency checks only. Permissions are rechecked on every page. */
export function nextCursor(ctx: SpaceContext, offset: number, version: string): string {
  const digest = createHash('sha256')
    .update(JSON.stringify([ctx.spaceId, ctx.userId, ctx.grantId, version, offset]))
    .digest('base64url');
  return offset + '.' + digest;
}
export function pageOffset(
  ctx: SpaceContext,
  query: Record<string, unknown>,
  version: string,
): number {
  const cursor = query.cursor;
  if (cursor === undefined) return 0;
  if (typeof cursor !== 'string' || !/^[1-9][0-9]{0,15}\.[a-zA-Z0-9_-]{43}$/.test(cursor))
    invalid();
  const offset = Number(cursor.split('.')[0]);
  if (!Number.isSafeInteger(offset)) invalid();
  if (nextCursor(ctx, offset, version) !== cursor)
    throw new SpaceError(409, 'SPACE_PAGE_CHANGED', 'Refresh the list before continuing.');
  return offset;
}
