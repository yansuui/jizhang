import { sumFinancialExecutionCents } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { canonicalFinancialPayload } from './financial-operation-store.js';
import {
  financialCriticalFacts,
  financialCriticalFactsEqual,
  readFinancialRefundSplits,
  type FinancialRefundSplitRecord,
} from './financial-source-lifecycle.js';
import type { AssessedRefundSet, AssessedSplitRow, TransactionFactRow } from './financial-planning-types.js';

interface Confirmation {
  refund_tx_id: string;
  revision: number;
  status: string;
  splits_json: string;
  facts_json: string;
}

function* batches(ids: string[]): Generator<string[]> {
  for (let i = 0; i < ids.length; i += 400) yield ids.slice(i, i + 400);
}

/** A single read-only validity check shared by planning and expense presentation. */
export class RefundSplitReader {
  constructor(protected readonly db: Db) {}

  transactionRowById(id: string): TransactionFactRow | undefined {
    return this.db
      .prepare(
        `SELECT id, type, amount_cents, category_id, account_id, date, is_refund, deleted, financial_purpose
           FROM transactions WHERE id = ?`,
      )
      .get(id) as TransactionFactRow | undefined;
  }

  assessRefundSets(scope: {
    readonly refundTransactionIds?: readonly string[] | undefined;
    readonly originalTransactionIds?: readonly string[] | undefined;
  }): {
    sets: Map<string, AssessedRefundSet>;
    rows: AssessedSplitRow[];
    attributedFor: (refundTransactionId: string) => number;
    remainingFor: (originalTransactionId: string, excludeRefundId?: string) => number;
  } {
    // A competing refund may have siblings on other originals. Traverse the
    // connected graph before assessing any set or cap: examining only the row
    // that touches the requested original can make a stale set look valid.
    const all = new Map<string, FinancialRefundSplitRecord>();
    const seenOriginals = new Set<string>();
    const seenRefunds = new Set<string>();
    let originals = [...new Set(scope.originalTransactionIds ?? [])];
    let refunds = [...new Set(scope.refundTransactionIds ?? [])];
    while (originals.length > 0 || refunds.length > 0) {
      const nextOriginals: string[] = [];
      const nextRefunds: string[] = [];
      const found: FinancialRefundSplitRecord[] = [];
      if (originals.length > 0) {
        for (const id of originals) seenOriginals.add(id);
        for (const batch of batches(originals)) {
          found.push(...readFinancialRefundSplits(this.db, { originalTransactionIds: batch }));
        }
      }
      if (refunds.length > 0) {
        for (const id of refunds) seenRefunds.add(id);
        for (const batch of batches(refunds)) {
          found.push(...readFinancialRefundSplits(this.db, { refundTransactionIds: batch }));
        }
      }
      for (const record of found) {
        all.set(record.id, record);
        if (!seenOriginals.has(record.originalTransactionId)) nextOriginals.push(record.originalTransactionId);
        if (!seenRefunds.has(record.refundTransactionId)) nextRefunds.push(record.refundTransactionId);
      }
      originals = [...new Set(nextOriginals)];
      refunds = [...new Set(nextRefunds)];
    }

    // List pages can touch many sets. Load facts and latest confirmations by batch,
    // including siblings outside the page and any competing refunds.
    const factIds = new Set(scope.originalTransactionIds);
    const setIds = new Set<string>();
    for (const record of all.values()) {
      factIds.add(record.originalTransactionId);
      factIds.add(record.refundTransactionId);
      setIds.add(record.refundTransactionId);
    }
    const factsById = new Map<string, TransactionFactRow>();
    for (const batch of batches([...factIds])) {
      const facts = this.db.prepare(`SELECT id, type, amount_cents, category_id, account_id, date, is_refund, deleted, financial_purpose
        FROM transactions WHERE id IN (${batch.map(() => '?').join(',')})`).all(...batch) as TransactionFactRow[];
      for (const fact of facts) factsById.set(fact.id, fact);
    }
    const confirmations = new Map<string, Confirmation>();
    for (const batch of batches([...setIds])) {
      const latest = this.db.prepare(`SELECT refund_tx_id, revision, status, splits_json, facts_json
        FROM financial_refund_split_sets AS s WHERE refund_tx_id IN (${batch.map(() => '?').join(',')})
          AND revision = (SELECT MAX(revision) FROM financial_refund_split_sets WHERE refund_tx_id=s.refund_tx_id)`)
        .all(...batch) as Confirmation[];
      for (const item of latest) confirmations.set(item.refund_tx_id, item);
    }
    const rows: AssessedSplitRow[] = [...all.values()].map((record) => {
      const refundRow = factsById.get(record.refundTransactionId);
      const originalRow = factsById.get(record.originalTransactionId);
      return {
        record,
        refundRow,
        originalRow,
        reason: this.rowReason(record, refundRow, originalRow),
      };
    });

    const sets = new Map<string, AssessedRefundSet>();
    for (const row of rows) {
      const key = row.record.refundTransactionId;
      const existing = sets.get(key);
      if (existing === undefined) {
        sets.set(key, {
          refundTransactionId: key,
          rows: [row],
          valid: row.reason === null,
          reason: row.reason,
        });
      } else {
        existing.rows.push(row);
        if (row.reason !== null) {
          existing.valid = false;
          existing.reason = existing.reason ?? row.reason;
        }
      }
    }

    // A row-level match is not enough: a partial or tampered set must not
    // contradict its latest confirmation, nor exceed the refund itself.
    for (const set of sets.values()) {
      if (!set.valid) continue;
      const latest = confirmations.get(set.refundTransactionId);
      const sorted = [...set.rows].sort((a, b) => a.record.originalTransactionId.localeCompare(b.record.originalTransactionId));
      const snapshots = sorted.map(({ record }) => ({ originalTransactionId: record.originalTransactionId, amountCents: record.amountCents }));
      const facts = { refund: sorted[0]?.record.refundFacts ?? null, originals: sorted.map(({ record }) => ({ transactionId: record.originalTransactionId, facts: record.originalFacts })) };
      try {
        const refundAmount = sorted[0]?.refundRow?.amount_cents;
        if (latest === undefined || latest.status !== 'confirmed' ||
            sorted.some(({ record }) => record.setRevision !== latest.revision) ||
            canonicalFinancialPayload(JSON.parse(latest.splits_json)) !== canonicalFinancialPayload(snapshots) ||
            canonicalFinancialPayload(JSON.parse(latest.facts_json)) !== canonicalFinancialPayload(facts) ||
            refundAmount === undefined || sorted.reduce((sum, row) => sum + BigInt(row.record.amountCents), 0n) > BigInt(refundAmount)) {
          throw new Error('Inconsistent refund confirmation');
        }
      } catch {
        set.valid = false;
        set.reason = 'split-invalidated';
      }
    }

    const byOriginal = new Map<string, AssessedSplitRow[]>();
    for (const row of rows) {
      const id = row.record.originalTransactionId;
      const entries = byOriginal.get(id) ?? [];
      entries.push(row);
      byOriginal.set(id, entries);
    }
    const amountOn = (originalId: string, excludeRefundId?: string): number[] =>
      (byOriginal.get(originalId) ?? [])
        .filter(({ record }) => record.refundTransactionId !== excludeRefundId && sets.get(record.refundTransactionId)?.valid)
        .map(({ record }) => record.amountCents);

    // Compute every cap against the same initially valid sets. Invalidating as
    // we iterate would make overlapping over-cap originals depend on row order.
    const overCapOriginals = new Set<string>();
    for (const originalId of byOriginal.keys()) {
      if (sumFinancialExecutionCents(amountOn(originalId)) > (factsById.get(originalId)?.amount_cents ?? 0)) overCapOriginals.add(originalId);
    }
    for (const set of sets.values()) {
      if (!set.valid || !set.rows.some((row) => overCapOriginals.has(row.record.originalTransactionId))) continue;
      set.valid = false;
      set.reason = set.reason ?? 'over-refund';
    }

    return {
      sets,
      rows,
      attributedFor: (refundTransactionId: string): number => {
        const set = sets.get(refundTransactionId);
        if (set === undefined || !set.valid) return 0;
        return sumFinancialExecutionCents(set.rows.map((row) => row.record.amountCents));
      },
      remainingFor: (originalTransactionId: string, excludeRefundId?: string): number => {
        const amount = factsById.get(originalTransactionId)?.amount_cents ?? 0;
        const used = sumFinancialExecutionCents(amountOn(originalTransactionId, excludeRefundId));
        return Math.max(0, amount - used);
      },
    };
  }

  private rowReason(
    record: FinancialRefundSplitRecord,
    refundRow: TransactionFactRow | undefined,
    originalRow: TransactionFactRow | undefined,
  ): string | null {
    if (refundRow === undefined) return 'refund-purged';
    if (refundRow.deleted === 1) return 'refund-deleted';
    if (refundRow.type !== 1 || refundRow.is_refund !== 1) return 'refund-not-refund';
    if (
      record.refundFacts === null ||
      !financialCriticalFactsEqual(
        record.refundFacts,
        financialCriticalFacts({
          amountCents: refundRow.amount_cents,
          type: refundRow.type,
          isRefund: refundRow.is_refund === 1,
        }),
      )
    ) {
      return 'refund-changed';
    }
    if (originalRow === undefined) return 'original-purged';
    if (originalRow.deleted === 1) return 'original-deleted';
    if (originalRow.type !== 0 || originalRow.is_refund === 1) return 'original-not-expense';
    if (
      record.originalFacts === null ||
      !financialCriticalFactsEqual(
        record.originalFacts,
        financialCriticalFacts({
          amountCents: originalRow.amount_cents,
          type: originalRow.type,
          isRefund: originalRow.is_refund === 1,
        }),
      )
    ) {
      return 'original-changed';
    }
    if (record.state !== 'active') return record.invalidReason ?? 'split-invalidated';
    return null;
  }
}
