import type { Db } from '../db/index.js';
import { RefundSplitReader } from './refund-split-reader.js';
import { ValidationError } from './transaction-errors.js';
import type { RefundDetail, RefundSummary } from './transaction-types.js';

interface Receipt {
  original_id: string;
  same_account: number;
  original_amount: number;
  id: string;
  amount_cents: number;
  date: number;
  note: string;
  updated_at: number;
  original_count: number;
  source_count: number;
  has_history: number;
}

interface ExpenseRefunds {
  summary: RefundSummary;
  sameAccountCents: number;
  excludedRefund: boolean;
  details: RefundDetail[];
}

function sumCents(left: number, right: number): number {
  const sum = left + right;
  if (!Number.isSafeInteger(sum)) throw new ValidationError('关联退款合计超出安全整数范围。');
  return sum;
}

/**
 * Project a page in one snapshot. A split can outlive the legacy link or exist
 * independently of it. Include the pair only once, and never write links on read.
 */
export function readExpenseRefunds(
  db: Db,
  originalIds: string[],
  includeDetails = false,
  asOf = Infinity,
): Map<string, ExpenseRefunds> {
  const result = new Map<string, ExpenseRefunds>();
  if (originalIds.length === 0) return result;
  const rows = db.prepare(`
    WITH selected(id) AS (VALUES ${originalIds.map(() => '(?)').join(',')}),
    pairs AS (
      SELECT original_tx_id, refund_tx_id, created_at FROM refund_links
       WHERE original_tx_id IN (SELECT id FROM selected)
      UNION ALL
      SELECT original_tx_id, refund_tx_id, created_at FROM financial_refund_splits
       WHERE original_tx_id IN (SELECT id FROM selected)
    ), sources AS (
      SELECT refund_tx_id, original_tx_id, original_count FROM refund_links
       WHERE refund_tx_id IN (SELECT refund_tx_id FROM pairs)
      UNION ALL
      SELECT refund_tx_id, original_tx_id, 0 FROM financial_refund_splits
       WHERE refund_tx_id IN (SELECT refund_tx_id FROM pairs)
    ), sizes AS (
      SELECT refund_tx_id, MAX(original_count) AS original_count, COUNT(DISTINCT original_tx_id) AS source_count
        FROM sources GROUP BY refund_tx_id
    )
    SELECT t.account_id = o.account_id AS same_account, p.original_tx_id AS original_id, o.amount_cents AS original_amount,
           t.id, t.amount_cents, t.date, ${includeDetails ? 't.note' : "''"} AS note, t.updated_at,
           s.original_count, s.source_count,
           EXISTS (SELECT 1 FROM financial_refund_split_sets WHERE refund_tx_id = t.id) AS has_history
      FROM pairs p JOIN transactions t ON t.id = p.refund_tx_id
      JOIN transactions o ON o.id = p.original_tx_id
      JOIN sizes s ON s.refund_tx_id = t.id
     WHERE t.deleted = 0 AND t.is_refund = 1 AND t.type = 1 AND o.deleted = 0 AND o.type = 0
     GROUP BY p.original_tx_id, p.refund_tx_id
     ORDER BY p.original_tx_id, MIN(p.created_at), t.id
  `).all(...originalIds) as Receipt[];
  if (!rows.length) return result;

  const assessment = new RefundSplitReader(db).assessRefundSets({ refundTransactionIds: rows.map(row => row.id) });
  for (const row of rows) {
    const set = assessment.sets.get(row.id);
    const originalCount = Math.max(row.original_count, row.source_count);
    let attribution: RefundDetail['attribution'] = 'review';
    let attributedCents: number | null = null;
    if (set?.valid) {
      const share = set.rows.find(entry => entry.record.originalTransactionId === row.original_id);
      attributedCents = share?.record.amountCents ?? null;
      // An unassigned part could still change any one expense's remaining amount.
      if (assessment.attributedFor(row.id) === row.amount_cents) {
        attribution = 'split';
        attributedCents ??= 0;
      }
    } else if (!set && !row.has_history && row.source_count === originalCount) {
      if (originalCount === 1) {
        attribution = 'direct';
        attributedCents = row.amount_cents;
      } else {
        attribution = 'shared';
      }
    }

    const previous = result.get(row.original_id);
    const prior = previous?.summary;
    const attributedRefundCents = sumCents(prior?.attributedRefundCents ?? 0, attributedCents ?? 0);
    const pending = prior?.remainingRefundableCents === null || attribution === 'shared' || attribution === 'review';
    const summary: RefundSummary = {
      refundCount: (prior?.refundCount ?? 0) + 1,
      totalRefundCents: sumCents(prior?.totalRefundCents ?? 0, row.amount_cents),
      hasSharedRefund: prior?.hasSharedRefund === true || originalCount > 1,
      attributedRefundCents,
      remainingRefundableCents: pending ? null : Math.max(0, row.original_amount - attributedRefundCents),
    };
    const details = previous?.details ?? [];
    if (includeDetails) {
      details.push({
        id: row.id, amountCents: row.amount_cents, date: row.date, note: row.note, updatedAt: row.updated_at,
        originalCount, attribution, attributedCents,
      });
    }
    const eligible = row.same_account === 1 && row.date <= asOf &&
      (attribution === 'direct' || attribution === 'split');
    result.set(row.original_id, {
      summary, details,
      sameAccountCents: sumCents(previous?.sameAccountCents ?? 0, eligible ? attributedCents ?? 0 : 0),
      excludedRefund: !eligible || previous?.excludedRefund === true,
    });
  }
  return result;
}
