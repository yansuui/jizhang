import { createHash } from 'node:crypto';
import { expenseContribution, incomeContribution } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { ReportTotals, safeCents } from './report-totals.js';
import { ValidationError } from './transaction-errors.js';
import { salaryTransactionPredicate } from './salary-classification.js';

const kinds = ['all', 'cashflow', 'expense', 'income', 'ordinary', 'refund', 'salary', 'transfer'];
const filters = new Set(['kind', 'accountId', 'from', 'to', 'limit', 'offset']);
const dailyFilters = new Set(['accountId', 'from', 'to', 'timeZone']);

type Entry = {
  id: string;
  date: number;
  updatedAt: number;
  amountCents: number;
  note: string;
} & (
  | { source: 'transaction'; kind: 'expense' | 'ordinary' | 'refund' | 'salary'; categoryId: string; accountId: string }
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
const cashflow = `
  SELECT 'transaction' AS source, id, date, updated_at AS updatedAt, amount_cents AS amountCents, note,
         CASE WHEN type = 0 THEN 'expense' WHEN is_refund = 1 THEN 'refund'
              WHEN ${salaryTransactionPredicate} THEN 'salary' ELSE 'ordinary' END AS kind,
         account_id AS accountId, category_id AS categoryId, NULL AS fromAccountId, NULL AS toAccountId
    FROM transactions WHERE deleted = 0
  UNION ALL
  SELECT 'salary', id, date, updated_at, amount_cents, note, 'salary', account_id, NULL, NULL, NULL
    FROM salary_records WHERE deleted = 0`;

const entries = `${cashflow}
  UNION ALL
  SELECT 'transfer', id, date, updated_at, amount_cents, note, 'transfer', NULL, NULL, from_account_id, to_account_id
    FROM transfers WHERE deleted = 0`;

function scope(query: Record<string, unknown>, allowed: Set<string>) {
  if (Object.keys(query).some((key) => !allowed.has(key))) throw new ValidationError('Unknown ledger filter.');
  const account = query['accountId'];
  const from = integer(query['from'], 'from');
  const to = integer(query['to'], 'to');
  if (account !== undefined && (typeof account !== 'string' || !account.trim() || account.length > 128)) {
    throw new ValidationError('accountId must be a single non-empty exact ID.');
  }
  if (from !== undefined && to !== undefined && from >= to) throw new ValidationError('from must precede to.');
  return { account, from, to };
}

type CashflowEntry = Exclude<Entry, { source: 'transfer' }>;

function addCashflow(totals: ReportTotals, row: CashflowEntry) {
  if (row.source === 'salary') {
    totals.add(row.amountCents, 0, 0, row.amountCents);
    return;
  }
  const txn = { ...row, type: row.kind === 'expense' ? 0 : 1, isRefund: row.kind === 'refund' };
  const income = incomeContribution(txn);
  totals.add(income, expenseContribution(txn), txn.isRefund ? income : 0, row.kind === 'salary' ? income : 0);
}

/** The calendar and its drilldown must include the same salary and transaction rows. */
export function dailyLedgerSummary(db: Db, query: Record<string, unknown>) {
  const { account, from, to } = scope(query, dailyFilters);
  if (from === undefined || to === undefined || to > 253_402_300_800_000 || to - from > 32 * 86_400_000 ||
      query['timeZone'] !== 'Asia/Shanghai') {
    throw new ValidationError('请提供不超过 32 天的有效时间范围和 Asia/Shanghai 时区。');
  }
  const items = reviewDays(db, { from, to }, account).map(({ day, incomeCents, expenseCents, count }) =>
    ({ day, incomeCents, expenseCents, count }));
  return { items };
}

/** Shared by the calendar, daily review and monthly report, including standalone income. */
export function reviewDays(db: Db, { from, to }: { from: number; to: number }, account?: string) {
  const formatter = new Intl.DateTimeFormat('en-US', {
    timeZone: 'Asia/Shanghai', year: 'numeric', month: '2-digit', day: '2-digit',
  });
  const params = account === undefined ? [from, to] : [from, to, account];
  const rows = db.prepare(`SELECT * FROM (${cashflow}) WHERE date >= ? AND date < ?
    ${account === undefined ? '' : 'AND accountId = ?'}`).iterate(...params) as IterableIterator<CashflowEntry>;
  const days = new Map<string, { totals: ReportTotals; count: number; standaloneCents: number; standaloneCount: number }>();
  for (const row of rows) {
    const parts = formatter.formatToParts(row.date);
    const part = (type: Intl.DateTimeFormatPartTypes) => parts.find((p) => p.type === type)!.value;
    const day = `${part('year')}-${part('month')}-${part('day')}`;
    const bucket = days.get(day) ?? { totals: new ReportTotals(), count: 0, standaloneCents: 0, standaloneCount: 0 };
    if (row.source === 'salary') {
      bucket.standaloneCents = safeCents(bucket.standaloneCents + row.amountCents);
      bucket.standaloneCount++;
    }
    addCashflow(bucket.totals, row);
    bucket.count++;
    days.set(day, bucket);
  }
  const items = [...days].map(([day, { totals, count, standaloneCount, standaloneCents }]) => ({
    standaloneCount, standaloneCents, refundIncomeCents: totals.refundIncomeCents,
    day, incomeCents: totals.incomeCents, expenseCents: totals.expenseCents, count,
  }));
  return items.sort((a, b) => b.day.localeCompare(a.day));
}

export function listLedgerEntries(db: Db, query: Record<string, unknown>) {
  const { account, from, to } = scope(query, filters);
  const kind = query['kind'] ?? 'all';
  const limit = integer(query['limit'], 'limit') ?? 50;
  const offset = integer(query['offset'], 'offset') ?? 0;
  if (typeof kind !== 'string' || !kinds.includes(kind)) throw new ValidationError('Invalid ledger kind.');
  if (limit < 1 || limit > 500) throw new ValidationError('limit must be between 1 and 500.');

  const where: string[] = [];
  const params: (string | number)[] = [];
  if (account !== undefined) {
    where.push('(accountId = ? OR fromAccountId = ? OR toAccountId = ?)');
    params.push(account, account, account);
  }
  if (from !== undefined) { where.push('date >= ?'); params.push(from); }
  if (to !== undefined) { where.push('date < ?'); params.push(to); }
  if (kind === 'income') {
    where.push("kind IN ('ordinary', 'refund', 'salary')");
  } else if (kind !== 'all' && kind !== 'cashflow') {
    where.push('kind = ?');
    params.push(kind);
  }

  // A single SQLite read snapshot supplies totals, revision and rows. Keep only the requested
  // page in JS. Hash even off-page changes with identical counts, timestamps and amounts.
  const predicate = where.length ? 'WHERE ' + where.join(' AND ') : '';
  const rows = db.prepare(`SELECT * FROM (${kind === 'cashflow' ? cashflow : entries}) ${predicate}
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
    if (row.source === 'transfer') transferCents = safeCents(transferCents + row.amountCents);
    else addCashflow(sums, row);
  }
  return {
    items, total, offset, limit, revision: hash.digest('hex'),
    summary: { ...sums, surplusCents: sums.surplusCents, transferCents },
  };
}
