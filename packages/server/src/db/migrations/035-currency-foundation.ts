import type { Db } from '../index.js';
import type { Migration } from '../migrate.js';

// Candidate for isolated copies only. Do not register in MIGRATIONS: clients that
// understand only cents must not be allowed to read a foreign-currency ledger.
// The existing rows remain the sole source of truth, including deleted history.
const amounts: Record<string, readonly string[]> = {
  accounts: ['initial_balance'],
  transactions: ['amount'],
  salary_records: ['amount'],
  transfers: ['amount'],
  refund_links: [],
  budget_allocations: [],
  recurring_rules: ['amount'],
  recurring_occurrences: ['amount'],
  asset_items: ['purchase_price', 'sale_price'],
  assistant_import_batch_rows: ['amount'],
  financial_config_revisions: ['essential_monthly'],
  financial_period_revisions: ['confirmed_income'],
  financial_refund_splits: ['amount'],
  manual_goal_openings: ['opening'],
  manual_goal_entries: ['amount'],
  financial_fund_grant_revisions: ['source_amount'],
  financial_fund_grant_sources: ['amount'],
  financial_fund_income_allocations: ['amount'],
  financial_fund_income_allocation_revisions: ['amount'],
  account_reconciliation_adjustments: ['book_balance', 'actual_balance', 'adjustment'],
  loans: ['principal'],
  loan_repayments: ['principal'],
  installment_plans: ['fee'],
  installment_payments: ['principal'],
  investment_events: ['amount', 'fee', 'price'],
};

function aliases(table: string, fields: readonly string[]) {
  if (table === 'transfers')
    return ['amount_cents AS sent_minor', 'amount_cents AS received_minor'];
  return fields.map((field) => field + '_cents AS ' + field + '_minor');
}

// No quote, synthetic fee, new ID, or copied amount. Allocation snapshots and
// refund links are preserved verbatim and are never replayed as cash movements.
const sql = Object.entries(amounts)
  .map(([table, fields]) => {
    const columns = ['rowid AS source_rowid', '*', "'CNY' AS currency", ...aliases(table, fields)];
    return (
      'CREATE VIEW currency_' + table + ' AS SELECT ' + columns.join(', ') + ' FROM ' + table + ';'
    );
  })
  .join('\n');

function sourceColumns(db: Db, table: string) {
  return db.pragma('main.table_info(' + table + ')') as { name: string; pk: number }[];
}

function identifier(name: string) {
  return '"' + name.replaceAll('"', '""') + '"';
}

// JSON is retained byte-for-byte. Do not reserialize a historical snapshot just
// to validate its money fields, or round a fractional value via JSON.parse.
function checkSnapshots(db: Db) {
  const invalid = db
    .prepare(
      `
    WITH snapshots(body) AS (
      SELECT value_json FROM settings WHERE key GLOB 'monthly-budget:*'
      UNION ALL SELECT allocations_json FROM budget_allocations
      UNION ALL SELECT targets_json FROM financial_fund_grant_revisions
      UNION ALL SELECT targets_json FROM financial_fund_income_allocations
      UNION ALL SELECT targets_json FROM financial_fund_income_allocation_revisions
    )
    SELECT 1 FROM snapshots, json_tree(snapshots.body) AS field
    WHERE field.key IN ('amountCents','limitCents','totalCents','growth','reserve','essentials','joy')
      AND (field.type <> 'integer' OR field.atom NOT BETWEEN 0 AND 9007199254740991)
    LIMIT 1`,
    )
    .get();
  if (invalid) throw new Error('Invalid amount in budget or allocation snapshot');
}

/** Refuse drift, including unreviewed amount fields, fractional SQLite values and unsafe integers. */
export function verifyCurrencyMapping(db: Db) {
  const columns = db
    .prepare(
      `
    SELECT m.name AS source, p.name AS field
    FROM sqlite_schema m JOIN pragma_table_info(m.name) p
    WHERE m.type='table' AND p.name GLOB '*_cents'
  `,
    )
    .all() as { source: string; field: string }[];
  const expected = new Set(
    Object.entries(amounts).flatMap(([table, fields]) =>
      fields.map((field) => table + '.' + field + '_cents'),
    ),
  );
  for (const { source, field } of columns) {
    if (!expected.delete(source + '.' + field)) throw new Error('Unexpected ledger amount column');
  }
  if (expected.size) throw new Error('Missing ledger amount column');

  checkSnapshots(db);
  let mappedRows = 0;
  for (const [table, fields] of Object.entries(amounts)) {
    const invalid = ["p.currency IS NOT 'CNY'"];
    for (const { name, pk } of sourceColumns(db, table)) {
      if (pk) invalid.push('p.' + identifier(name) + ' IS NOT s.' + identifier(name));
    }
    for (const field of fields) {
      const cents = 's.' + field + '_cents';
      invalid.push(`(${cents} IS NOT NULL AND (typeof(${cents}) <> 'integer'
        OR ${cents} NOT BETWEEN -9007199254740991 AND 9007199254740991))`);
      const legs = table === 'transfers' ? ['sent', 'received'] : [field];
      for (const leg of legs) {
        const minor = 'p.' + leg + '_minor';
        invalid.push(minor + ' IS NOT ' + cents, 'typeof(' + minor + ') <> typeof(' + cents + ')');
      }
    }
    const count = db
      .prepare('SELECT COUNT(*) FROM ' + table)
      .pluck()
      .get() as number;
    if (
      db
        .prepare('SELECT COUNT(*) FROM currency_' + table)
        .pluck()
        .get() !== count ||
      db
        .prepare(
          `SELECT 1 FROM ${table} s LEFT JOIN currency_${table} p ON p.source_rowid = s.rowid
          WHERE ${invalid.join(' OR ')} LIMIT 1`,
        )
        .get()
    ) {
      throw new Error('Currency projection differs from original ledger: ' + table);
    }
    mappedRows += count;
  }
  return { mappedRows, mappedTables: Object.keys(amounts).length, amountColumns: columns.length };
}

export const CURRENCY_FOUNDATION: Migration = {
  version: 35,
  name: 'currency-foundation',
  sql,
  run: verifyCurrencyMapping,
};

/**
 * Exercise the existing reports against the projected values on the private
 * rehearsal connection. Main views resolve their inputs in main, so there is
 * no recursion. This bridge is valid only for the verified all-CNY snapshot.
 */
export function useProjectedCnyAmounts(db: Db) {
  const mapping = verifyCurrencyMapping(db);
  for (const [table, fields] of Object.entries(amounts)) {
    const select = sourceColumns(db, table).map(({ name }) => {
      const column = identifier(name);
      if (!fields.some((field) => name === field + '_cents')) return column;
      const projected = table === 'transfers' ? 'sent_minor' : name.replace(/_cents$/, '_minor');
      return projected + ' AS ' + column;
    });
    // The recurring CSV contract uses the original insertion order.
    if (table === 'recurring_rules') select.push('source_rowid AS rowid');
    db.exec(
      'CREATE TEMP VIEW ' +
        table +
        ' AS SELECT ' +
        select.join(', ') +
        ' FROM main.currency_' +
        table,
    );
  }
  return mapping;
}
