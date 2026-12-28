import { createHash } from 'node:crypto';
import { expenseContribution, incomeContribution } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { ReportTotals, safeCents } from './report-totals.js';
import { ValidationError } from './transaction-errors.js';

const kinds = ['all', 'expense', 'income', 'ordinary', 'refund', 'salary', 'transfer'];
const filters = new Set(['kind', 'accountId', 'from', 'to', 'limit', 'offset']);

type Entry = {
  id: string;
  date: number;
  updatedAt: number;
  amountCents: number;
  note: string;
} & (
  | { source: 'transaction'; kind: 'expense' | 'ordinary' | 'refund'; categoryId: string; accountId: string }
  | { source: 'salary'; kind: 'salary'; accountId: string }
  | { source: 'transfer'; kind: 'transfer'; fromAccountId: string; toAccountId: string }
);

function integer(value: unknown, field: string): number | undefined {
  if (value === undefined) return undefined;
  if (typeof value !== 'string' || !/^(0|[1-9][0-9]*)$/.test(value) || !Number.isSafeInteger(Number(value))) {
    throw new ValidationError(field + ' must be a non-negative safe integer.');
  }
  return Number(value);
}

/** One row per source record. In particular neither grant sources nor refund links are money movements. */
const entries = `
  SELECT 'transaction' AS source, id, date, updated_at AS updatedAt, amount_cents AS amountCents, note,
         CASE WHEN type = 0 THEN 'expense' WHEN is_refund = 1 THEN 'refund' ELSE 'ordinary' END AS kind,
         account_id AS accountId, category_id AS categoryId, NULL AS fromAccountId, NULL AS toAccountId
    FROM transactions WHERE deleted = 0
  UNION ALL
  SELECT 'salary', id, date, updated_at, amount_cents, note, 'salary', account_id, NULL, NULL, NULL
    FROM salary_records WHERE deleted = 0
  UNION ALL
  SELECT 'transfer', id, date, updated_at, amount_cents, note, 'transfer', NULL, NULL, from_account_id, to_account_id
    FROM transfers WHERE deleted = 0`;

export function listLedgerEntries(db: Db, query: Record<string, unknown>) {
  if (Object.keys(query).some((key) => !filters.has(key))) throw new ValidationError('Unknown ledger filter.');
  const kind = query['kind'] ?? 'all';
  const account = query['accountId'];
  const from = integer(query['from'], 'from');
  const to = integer(query['to'], 'to');
  const limit = integer(query['limit'], 'limit') ?? 50;
  const offset = integer(query['offset'], 'offset') ?? 0;
  if (typeof kind !== 'string' || !kinds.includes(kind)) throw new ValidationError('Invalid ledger kind.');
  if (limit < 1 || limit > 500) throw new ValidationError('limit must be between 1 and 500.');
  if (from !== undefined && to !== undefined && from >= to) throw new ValidationError('from must precede to.');

  const where: string[] = [];
  const params: (string | number)[] = [];
  if (account !== undefined) {
    if (typeof account !== 'string' || !account.trim() || account.length > 128) {
      throw new ValidationError('accountId must be a single non-empty exact ID.');
    }
    where.push('(accountId = ? OR fromAccountId = ? OR toAccountId = ?)');
    params.push(account, account, account);
  }
  if (from !== undefined) { where.push('date >= ?'); params.push(from); }
  if (to !== undefined) { where.push('date < ?'); params.push(to); }
  if (kind === 'income') {
    where.push("kind IN ('ordinary', 'refund', 'salary')");
  } else if (kind !== 'all') {
    where.push('kind = ?');
    params.push(kind);
  }

  // A single SQLite read snapshot supplies totals, revision and rows. Keep only the requested
  // page in JS. Hash even off-page changes with identical counts, timestamps and amounts.
  const predicate = where.length ? 'WHERE ' + where.join(' AND ') : '';
  const rows = db.prepare(`SELECT * FROM (${entries}) ${predicate}
    ORDER BY date DESC, source ASC, id ASC`).iterate(...params) as IterableIterator<Entry>;
  const hash = createHash('sha256');
  const items: Entry[] = [];
  const sums = new ReportTotals();
  let transferCents = 0;
  let total = 0;
  for (const row of rows) {
    hash.update(JSON.stringify(row));
    if (total >= offset && items.length < limit) items.push(row);
    total++;
    switch (row.source) {
      case 'transaction': {
        const txn = { ...row, type: row.kind === 'expense' ? 0 : 1, isRefund: row.kind === 'refund' };
        const income = incomeContribution(txn);
        sums.add(income, expenseContribution(txn), txn.isRefund ? income : 0, 0);
        break;
      }
      case 'salary':
        sums.add(row.amountCents, 0, 0, row.amountCents);
        break;
      case 'transfer':
        transferCents = safeCents(transferCents + row.amountCents);
        break;
    }
  }
  return {
    items, total, offset, limit, revision: hash.digest('hex'),
    summary: { ...sums, surplusCents: sums.surplusCents, transferCents },
  };
}
