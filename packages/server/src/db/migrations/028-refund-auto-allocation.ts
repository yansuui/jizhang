import type { Db } from '../index.js';
import { allocateRefundIncome } from '../../services/financial-fund-refund-allocation.js';
import { FinancialUnavailableError } from '../../services/financial-errors.js';
import { FinancialFundService } from '../../services/financial-fund-service.js';

/** No schema changes: refund decisions use the existing version-26 allocation tables. */
export const MIGRATION_028_REFUND_AUTO_ALLOCATION = '';

/**
 * One-time repair for live refunds that never received an allocation or split decision.
 * The migration runner owns the backup and transaction. Preserve all prior decisions,
 * including invalidated/cleared ones, so an upgrade never replaces a user's review.
 */
export function backfillRefundAllocations(db: Db): void {
  const refunds = db.prepare(`SELECT t.id FROM transactions t
    WHERE t.type=1 AND t.is_refund=1 AND t.deleted=0
      AND NOT EXISTS (SELECT 1 FROM financial_fund_income_allocations a WHERE a.transaction_id=t.id)
      AND NOT EXISTS (SELECT 1 FROM financial_refund_split_sets s WHERE s.refund_tx_id=t.id)
      AND NOT EXISTS (SELECT 1 FROM financial_refund_splits s WHERE s.refund_tx_id=t.id)
    ORDER BY t.id`).all() as { id: string }[];
  if (refunds.length === 0) return;
  try {
    new FinancialFundService(db).getConfig();
  } catch (error) {
    // A pre-existing unavailable fund config must not stop ordinary ledger startup.
    // Keep these refunds unresolved for the existing manual repair path; never guess ratios.
    if (error instanceof FinancialUnavailableError) return;
    throw error;
  }
  const now = Date.now();
  for (const row of refunds) {
    allocateRefundIncome(db, { transactionId: row.id, actorId: null, operationId: null,
      now, reason: 'refund-auto-backfill' });
  }
}
