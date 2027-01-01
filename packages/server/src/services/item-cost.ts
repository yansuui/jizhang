import { calculateItemCost, type ItemCostResult, type ItemCostSettings } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { ValidationError } from './transaction-errors.js';
import { readExpenseRefunds } from './transaction-refunds.js';

const COST_KEY = 'item.cost.v1.';

// Keep the settings and linked purchase in the same snapshot as the item, even on a filtered page.
export const ITEM_COST_SELECT =
  "(SELECT value_json FROM settings WHERE key = '" +
  COST_KEY +
  "' || i.id) AS cost_json, " +
  '(SELECT amount_cents FROM transactions WHERE id = i.purchase_transaction_id AND deleted = 0 AND type = 0) AS linked_price, ' +
  'EXISTS(SELECT 1 FROM asset_items other WHERE other.purchase_transaction_id = i.purchase_transaction_id ' +
  'AND other.id <> i.id AND other.deleted = 0) AS shared_purchase ';

export interface ItemCostRow {
  readonly cost_json: string | null;
  readonly linked_price: number | null;
  readonly shared_purchase: number;
  readonly purchase_transaction_id: string | null;
  readonly purchase_price_cents: number | null;
}

interface SavedCost extends ItemCostSettings {
  readonly refundCents: number | null;
}

export interface ItemCostDto extends SavedCost {
  readonly refundSource: 'manual' | 'linked' | 'unavailable';
  readonly estimatedValueCents: number | null;
  readonly depreciatedCents: number | null;
}

function cents(value: unknown, field: string): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
    throw new ValidationError(field + '须为非负整数分。');
  }
  return value;
}

function parseCost(raw: unknown, linked: boolean): SavedCost {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new ValidationError('请提供物品成本设置。');
  }
  const { method, usefulLifeDays, repairCents, residualCents, refundCents } = raw as Record<
    string,
    unknown
  >;
  if (method !== 'none' && method !== 'straightLine') throw new ValidationError('折旧方式无效。');
  if (usefulLifeDays != null && typeof usefulLifeDays !== 'number') {
    throw new ValidationError('使用天数须为整数。');
  }
  if (linked && refundCents != null)
    throw new ValidationError('已关联购入账单的物品不能手填退款。');
  return {
    method,
    usefulLifeDays: usefulLifeDays ?? null,
    residualCents: cents(residualCents, '残值'),
    repairCents: cents(repairCents, '维修费'),
    refundCents: linked ? null : cents(refundCents, '退款'),
  };
}

export function saveItemCost(
  db: Db,
  id: string,
  raw: unknown,
  linked: boolean,
  updatedAt: number,
): void {
  const cost = parseCost(raw, linked);
  db.prepare(
    'INSERT INTO settings (key, value_json, updated_at) VALUES (?, ?, ?) ' +
      'ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at',
  ).run(COST_KEY + id, JSON.stringify(cost), updatedAt);
}

/** Only guard user edits. Later linked refunds can lower the original basis without changing settings. */
export function validateItemCostEdit(price: number | null, cost: ItemCostDto): void {
  if (
    price === null &&
    (cost.method !== 'none' || cost.residualCents > 0 || (cost.refundCents ?? 0) > 0)
  ) {
    throw new ValidationError('请先填写购入金额，再设置退款或折旧。');
  }
  if (price !== null && cost.residualCents > price - (cost.refundCents ?? 0)) {
    throw new ValidationError('残值不能超过扣除退款后的购入金额。');
  }
}

/** Read each receipt once per original. Unresolved shared receipts must never be deducted in full. */
export function itemRefunds(db: Db, rows: ItemCostRow[], now: number): Map<string, number | null> {
  const ids = [
    ...new Set(rows.map((row) => row.purchase_transaction_id).filter((id) => id !== null)),
  ];
  const refunds = new Map<string, number | null>();
  for (let start = 0; start < ids.length; start += 200) {
    const batch = ids.slice(start, start + 200);
    const receipts = readExpenseRefunds(db, batch, true);
    for (const [id, expense] of receipts) {
      let total: number | null = 0;
      for (const receipt of expense.details) {
        if (receipt.date > now) continue;
        if (
          receipt.attribution === 'review' ||
          receipt.attribution === 'shared' ||
          receipt.attributedCents === null
        ) {
          total = null;
          break;
        }
        total += receipt.attributedCents;
      }
      refunds.set(id, total);
    }
  }
  return refunds;
}

export function itemCosts(
  row: ItemCostRow,
  heldDays: number,
  recoveryCents: number | null,
  refunds: Map<string, number | null>,
): Pick<ItemCostResult, 'netCostCents' | 'dailyCostCents'> & { cost: ItemCostDto } {
  const id = row.purchase_transaction_id;
  const saved: SavedCost =
    row.cost_json === null
      ? { method: 'none', usefulLifeDays: null, residualCents: 0, repairCents: 0, refundCents: 0 }
      : parseCost(JSON.parse(row.cost_json), id !== null);
  let refundCents = saved.refundCents;
  if (id !== null) {
    refundCents = refunds.has(id) ? refunds.get(id)! : 0;
    // A receipt may cover other goods. Only apply a non-zero refund to an unambiguous whole purchase.
    if (
      row.linked_price === null ||
      (refundCents !== 0 &&
        (row.shared_purchase ||
          row.purchase_price_cents !== row.linked_price ||
          (refundCents !== null && refundCents > row.linked_price)))
    ) {
      refundCents = null;
    }
  }
  const refundSource = id === null ? 'manual' : refundCents === null ? 'unavailable' : 'linked';
  try {
    const { netCostCents, dailyCostCents, estimatedValueCents, depreciatedCents } =
      calculateItemCost({
        ...saved,
        purchasePriceCents: row.purchase_price_cents,
        heldDays,
        recoveryCents,
        refundCents,
      });
    return {
      netCostCents,
      dailyCostCents,
      cost: { ...saved, refundSource, refundCents, estimatedValueCents, depreciatedCents },
    };
  } catch (error) {
    if (error instanceof RangeError) throw new ValidationError(error.message);
    throw error;
  }
}
