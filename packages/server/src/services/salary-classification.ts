import type { Db } from '../db/index.js';

/** Classify from the selected income category, never from a note or an allocation. */
export function salaryCategoryIds(db: Db): Set<string> {
  const rows = db.prepare("SELECT id FROM categories WHERE type=1 AND (id='builtin-income-salary' OR TRIM(name)='工资')").all() as { id: string }[];
  return new Set(rows.map((row) => row.id));
}

export function isSalaryTransaction(
  transaction: { type: number; isRefund?: boolean | undefined; categoryId: string },
  categories: ReadonlySet<string>,
): boolean {
  return transaction.type === 1 && transaction.isRefund !== true && categories.has(transaction.categoryId);
}

export const salaryTransactionPredicate = `type=1 AND is_refund=0 AND category_id IN
  (SELECT id FROM categories WHERE type=1 AND (id='builtin-income-salary' OR TRIM(name)='工资'))`;
