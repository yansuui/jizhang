import { createHash } from 'node:crypto';
import { expenseContribution, incomeContribution } from '@jizhang/shared';
import { AccountBalanceService } from '../services/account-balance-service.js';
import {
  FinancialOperationMismatchError,
  getFinancialOperation,
  runFinancialOperation,
} from '../services/financial-operation-store.js';
import { ReportTotals, safeCents } from '../services/report-totals.js';
import { salaryCategoryIds } from '../services/salary-classification.js';
import { ValidationError } from '../services/transaction-errors.js';
import { TransactionService } from '../services/transaction-service.js';
import type { TransactionDto } from '../services/transaction-types.js';
import {
  audit,
  conflict,
  forbidden,
  invalid,
  missing,
  nextCursor,
  onlyFields,
  pageOffset,
  type SpaceContext,
  SpaceError,
  type SpaceWrite,
  WRITE_FIELDS,
} from './access.js';

const PAGE_SIZE = 50;
const BILL_FIELDS = ['type', 'accountId', 'categoryId', 'amountCents', 'date', 'note'];
const ORIGINAL_FIELDS = ['transactionId', 'expectedUpdatedAt'];
const EVENTS = {
  POST: 'transaction-created',
  PATCH: 'transaction-updated',
  DELETE: 'transaction-deleted',
} as const;
type Method = keyof typeof EVENTS;
type Bill = Pick<
  TransactionDto,
  'id' | 'type' | 'amountCents' | 'accountId' | 'categoryId' | 'date' | 'note' | 'updatedAt'
>;

// Shared by the list, owner corrections and the restricted CSV projection.
// Qualify every reference so export joins cannot change the classification.
export const ORDINARY_FILTER = `t.deleted = 0 AND t.type IN (0, 1) AND t.is_refund = 0
  AND t.category_id <> 'builtin-income-refund'
  AND t.category_id NOT IN (SELECT id FROM categories
    WHERE type = 1 AND (id = 'builtin-income-salary' OR TRIM(name) = '工资'))
  AND NOT EXISTS (SELECT 1 FROM loan_repayments WHERE interest_transaction_id = t.id)
  AND NOT EXISTS (SELECT 1 FROM installment_bills WHERE bill_id = t.id)`;

// Every successful mutation appends exactly one event in the same transaction.
// An unrelated membership change or export must not advance this revision.
export function ledgerVersion(ctx: SpaceContext): string {
  const seq = ctx.db
    .prepare(
      `SELECT COALESCE(MAX(seq), 0) FROM space_audit
    WHERE event IN (?, ?, ?)`,
    )
    .pluck()
    .get(...Object.values(EVENTS));
  // The client reads balances and bills separately. Let it compare the two
  // snapshots without exposing audit sequence numbers to ordinary members.
  return createHash('sha256')
    .update(JSON.stringify([ctx.spaceId, ctx.userId, ctx.grantId, seq]))
    .digest('base64url');
}

export function accounts(ctx: SpaceContext) {
  const { items, totalBalanceCents } = new AccountBalanceService(ctx.db).balances();
  return {
    revision: ledgerVersion(ctx),
    totalBalanceCents: safeCents(totalBalanceCents),
    items: items.map(({ accountId, name, type, balanceCents, disabled, updatedAt }) => ({
      id: accountId,
      name,
      type,
      balanceCents: safeCents(balanceCents),
      disabled,
      updatedAt,
    })),
  };
}

export function categories(ctx: SpaceContext) {
  const salaries = salaryCategoryIds(ctx.db);
  const rows = ctx.db
    .prepare(
      `SELECT c.id, c.name, c.type, c.parent_id AS parentId, c.updated_at AS updatedAt
    FROM categories c WHERE c.deleted = 0 AND c.id <> 'builtin-income-refund'
      AND NOT EXISTS (SELECT 1 FROM categories child WHERE child.parent_id = c.id AND child.deleted = 0)
    ORDER BY c.type, c.sort_order, c.name, c.id`,
    )
    .all() as {
    id: string;
    name: string;
    type: number;
    parentId: string | null;
    updatedAt: number;
  }[];
  return { items: rows.filter((row) => !salaries.has(row.id)) };
}

function timestamp(value: unknown): number {
  if (
    typeof value !== 'string' ||
    !/^(0|[1-9][0-9]*)$/.test(value) ||
    !Number.isSafeInteger(Number(value))
  )
    invalid();
  return Number(value);
}

export function transactions(ctx: SpaceContext, query: Record<string, unknown>) {
  onlyFields(query, ['grantId', 'cursor', 'from', 'to']);
  const range: [] | [number, number] =
    query.from === undefined && query.to === undefined
      ? []
      : [timestamp(query.from), timestamp(query.to)];
  if (range.length === 2 && range[0] >= range[1]) invalid();
  const revision = ledgerVersion(ctx);
  const version = JSON.stringify(['transactions', revision, ...range]);
  const offset = pageOffset(ctx, query, version);
  const rows = ctx.db
    .prepare(
      `SELECT t.id, t.type, t.amount_cents AS amountCents,
      t.account_id AS accountId, t.category_id AS categoryId, t.date, t.note, t.updated_at AS updatedAt
    FROM transactions t WHERE ${ORDINARY_FILTER} ${range.length ? 'AND t.date >= ? AND t.date < ?' : ''}
    ORDER BY t.date DESC, t.id ASC`,
    )
    .iterate(...range) as IterableIterator<Bill>;
  const items: Bill[] = [];
  const totals = new ReportTotals();
  let total = 0;
  for (const row of rows) {
    totals.add(incomeContribution(row), expenseContribution(row), 0, 0);
    if (total >= offset && items.length < PAGE_SIZE) items.push(row);
    total++;
  }
  const { incomeCents, expenseCents, surplusCents } = totals;
  return {
    revision,
    items,
    total,
    limit: PAGE_SIZE,
    summary: { incomeCents, expenseCents, surplusCents },
    nextCursor: offset + PAGE_SIZE < total ? nextCursor(ctx, offset + PAGE_SIZE, version) : null,
  };
}

function saveBill(
  ctx: SpaceContext,
  method: Method,
  id: string | undefined,
  body: SpaceWrite,
): Bill | { id: string; deleted: true } {
  const service = new TransactionService(ctx.db, { actorId: ctx.userId, now: () => ctx.now });
  if (id !== undefined) {
    const updatedAt = ctx.db
      .prepare(
        `SELECT t.updated_at FROM transactions t
      WHERE t.id = ? AND ${ORDINARY_FILTER}`,
      )
      .pluck()
      .get(id);
    if (updatedAt !== body.expectedUpdatedAt) conflict();
    if (method === 'DELETE') {
      service.softDelete(id);
      return { id, deleted: true };
    }
  }

  const { type, accountId, categoryId, date, amountCents, note } = body;
  if (
    (type !== 0 && type !== 1) ||
    typeof note !== 'string' ||
    typeof date !== 'number' ||
    !Number.isSafeInteger(date) ||
    typeof amountCents !== 'number' ||
    !Number.isSafeInteger(amountCents) ||
    typeof accountId !== 'string' ||
    accountId.trim() !== accountId ||
    typeof categoryId !== 'string' ||
    categoryId.trim() !== categoryId ||
    categoryId === 'builtin-income-refund' ||
    salaryCategoryIds(ctx.db).has(categoryId)
  )
    invalid();

  // A shared correction confirms a complete new bill, even unchanged references.
  if (id !== undefined) service.assertReferencesUsable(type, categoryId, accountId);
  const fields = { type, accountId, categoryId, date, amountCents, note };
  const bill = id === undefined ? service.create(fields) : service.update(id, fields);
  // Two individually safe amounts can still make a summary unrepresentable.
  // Reject the first such write while it can still be rolled back.
  const total = ctx.db
    .prepare('SELECT SUM(amount_cents) FROM transactions WHERE deleted = 0 AND type = ?')
    .pluck()
    .get(type) as number;
  safeCents(total);
  return { id: bill.id, ...fields, updatedAt: bill.updatedAt };
}

function operationMismatch(): never {
  throw new SpaceError(
    409,
    'SPACE_OPERATION_MISMATCH',
    'The operation identifier has already been used.',
  );
}

export function writeTransaction(
  ctx: SpaceContext,
  method: Method,
  id: string | undefined,
  body: SpaceWrite,
) {
  if (ctx.role === 'viewer' || (method !== 'POST' && ctx.role !== 'owner')) forbidden();
  onlyFields(body, [
    ...WRITE_FIELDS,
    ...(method === 'DELETE' ? [] : BILL_FIELDS),
    ...(method === 'POST' ? [] : ORIGINAL_FIELDS),
  ]);
  if (
    method === 'POST'
      ? id !== undefined
      : !id || id !== body.transactionId || !Number.isSafeInteger(body.expectedUpdatedAt)
  )
    invalid();
  const { userId, spaceId, grantId, db, now } = ctx;
  const { operationId } = body;
  const resource = `/api/v1/spaces/${spaceId}/transactions${id === undefined ? '' : '/' + id}`;
  try {
    return runFinancialOperation(
      db,
      {
        actorId: userId,
        operationId,
        method,
        resource,
        canonicalPayload: body,
        now,
      },
      () => {
        // The operation namespace also includes invitations, exports and other
        // actions which have an audit entry but no financial receipt.
        if (db.prepare('SELECT 1 FROM space_audit WHERE operation_id = ?').get(operationId))
          operationMismatch();
        const bill = saveBill(ctx, method, id, body);
        audit(ctx, EVENTS[method], bill.id, operationId, grantId);
        return {
          statusCode: method === 'POST' ? 201 : 200,
          response: { userId, spaceId, grantId, ...bill },
        };
      },
    );
  } catch (error) {
    if (error instanceof FinancialOperationMismatchError) operationMismatch();
    if (error instanceof ValidationError) invalid();
    throw error;
  }
}

export function receipt(ctx: SpaceContext, operationId: string) {
  if (ctx.role === 'viewer') forbidden();
  const proof = ctx.db
    .prepare(
      `SELECT 1 FROM space_audit
    WHERE operation_id = ? AND actor_id = ? AND grant_id = ? AND event IN (?, ?, ?)`,
    )
    .get(operationId, ctx.userId, ctx.grantId, ...Object.values(EVENTS));
  if (!proof) missing();
  return getFinancialOperation(ctx.db, operationId, ctx.userId) ?? missing();
}
