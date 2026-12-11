import type { Db } from '../db/index.js';
import { allocateIncome, readIncomeAllocation } from './financial-fund-income-allocation.js';
import { FinancialFundService } from './financial-fund-service.js';
import { financialTransactionToken } from './financial-purpose-store.js';

interface RefundRow {
  readonly id: string;
  readonly type: number;
  readonly amount_cents: number;
  readonly category_id: string;
  readonly account_id: string;
  readonly date: number;
  readonly is_refund: number;
  readonly deleted: number;
}

/**
 * Join a newly committed refund to the four purposes in the ledger writer's transaction.
 * Existing ratio decisions keep their frozen ratios on source edits; legacy split decisions
 * keep their review lifecycle. No salary or independent operation is created here.
 */
export function allocateRefundIncome(db: Db, input: {
  readonly transactionId: string;
  readonly actorId: string | null;
  readonly operationId: string | null;
  readonly now: number;
  readonly reason?: 'refund-auto-allocation' | 'refund-auto-backfill';
  readonly sourceCreated?: boolean;
}): void {
  const row = db.prepare(`SELECT id,type,amount_cents,category_id,account_id,date,is_refund,deleted
    FROM transactions WHERE id=?`).get(input.transactionId) as RefundRow | undefined;
  if (row === undefined || row.deleted !== 0 || row.type !== 1 || row.is_refund !== 1) return;

  const existing = readIncomeAllocation(db, row.id);
  // Only a newly created receipt may reuse an id whose old split audit remains.
  // Editing an existing receipt must preserve even invalidated/cleared/purged review history.
  if (existing === undefined && !input.sourceCreated && (
    db.prepare('SELECT 1 FROM financial_refund_split_sets WHERE refund_tx_id=? LIMIT 1').get(row.id) !== undefined ||
    db.prepare('SELECT 1 FROM financial_refund_splits WHERE refund_tx_id=? LIMIT 1').get(row.id) !== undefined
  )) return;
  const config = existing === undefined
    ? new FinancialFundService(db).getConfig().config
    : { revision: 0, ratiosBps: existing.ratiosBps };
  allocateIncome(db, {
    ...input,
    expectedTransactionToken: financialTransactionToken({ id: row.id, type: row.type,
      amountCents: row.amount_cents, categoryId: row.category_id, accountId: row.account_id,
      date: row.date, isRefund: row.is_refund, deleted: row.deleted }),
    expectedFundConfigRevision: config.revision,
    reason: input.reason ?? 'refund-auto-allocation',
  }, config.ratiosBps, config.revision);
}

/**
 * Refresh only an existing ratio allocation after an internal category rewrite.
 * Unlike a normal save, this never creates an allocation for an undecided refund;
 * historical split-review decisions remain on their existing confirmation path.
 */
export function refreshRefundIncomeAllocation(db: Db, input: {
  readonly transactionId: string;
  readonly operationId?: string | null;
  readonly now: number;
}): void {
  if (readIncomeAllocation(db, input.transactionId) === undefined) return;
  allocateRefundIncome(db, {
    ...input,
    actorId: null,
    operationId: input.operationId ?? null,
    sourceCreated: false,
  });
}
