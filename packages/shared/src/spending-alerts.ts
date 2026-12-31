import { parseStatsMonth } from './stats-window.js';

/** Null disables only that rule. Percentages describe a ratio, e.g. 200 means twice the average. */
export interface SpendingAlertSettings {
  enabled: boolean;
  largeCents: number | null;
  duplicateMinutes: number | null;
  spikePercent: number | null;
  budgetPercent: number | null;
}

export const DEFAULT_SPENDING_ALERT_SETTINGS: Readonly<SpendingAlertSettings> = Object.freeze({
  enabled: true, largeCents: 100_000, duplicateMinutes: 5, spikePercent: 200, budgetPercent: 80,
});

/** Only booked, non-deleted gross expenses belong here. Do not join refunds onto the originals. */
export interface SpendingExpense {
  id: string;
  date: number;
  accountId: string;
  categoryId: string;
  amountCents: number;
}

export interface SpendingAlertCandidate {
  kind: 'large' | 'duplicate' | 'spike' | 'budget';
  /** Null only for the overall budget. */
  categoryId: string | null;
  /** Per transaction for duplicates, gross monthly spending for spikes and budget alerts. */
  amountCents: number;
  /** Threshold, monthly average (floored), or budget limit. Null for duplicates. */
  baselineCents: number | null;
  /** Newest first. Aggregate alerts provide at most three examples. */
  transactionIds: string[];
}

function within(value: unknown, min: number, max = Number.MAX_SAFE_INTEGER): value is number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= min && value <= max;
}

export function validateSpendingAlertSettings(input: unknown): SpendingAlertSettings {
  if (!input || typeof input !== 'object' || Array.isArray(input)
    || Object.keys(input).length !== Object.keys(DEFAULT_SPENDING_ALERT_SETTINGS).length
    || !Object.keys(DEFAULT_SPENDING_ALERT_SETTINGS).every((key) => Object.hasOwn(input, key))) {
    throw new RangeError('消费提醒设置字段不完整或含有未知字段。');
  }
  const { enabled, largeCents, duplicateMinutes, spikePercent, budgetPercent } = input as Record<string, unknown>;
  if (typeof enabled !== 'boolean' || (largeCents !== null && !within(largeCents, 1))
    || (duplicateMinutes !== null && !within(duplicateMinutes, 1, 60))
    || (spikePercent !== null && !within(spikePercent, 101, 1_000))
    || (budgetPercent !== null && !within(budgetPercent, 1, 100))) {
    throw new RangeError('消费提醒开关或阈值无效。');
  }
  return { enabled, largeCents, duplicateMinutes, spikePercent, budgetPercent };
}

// Shanghai is UTC+8 throughout the supported range, including the 1999 comparison months.
const BEIJING_OFFSET = 8 * 3_600_000;

/** Four consecutive Beijing calendar months. The target month is [from, to). */
export function spendingAlertWindow(month: string) {
  try {
    const { year, month: number } = parseStatsMonth(month);
    const first = (offset: number) => Date.UTC(year, number - 1 + offset, 1) - BEIJING_OFFSET;
    return { historyFrom: first(-3), from: first(0), to: first(1) };
  } catch {
    throw new RangeError('消费提醒月份必须为有效的 YYYY-MM。');
  }
}

function validId(value: string): boolean {
  return typeof value === 'string' && value.trim().length > 0;
}

function newestFirst(a: SpendingExpense, b: SpendingExpense): number {
  return b.date - a.date || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
}

function expenseRows(rows: readonly SpendingExpense[], historyFrom: number, to: number) {
  const unique = new Map<string, SpendingExpense>();
  for (const row of rows) {
    if (!validId(row.id) || !validId(row.accountId) || !validId(row.categoryId)
      || !within(row.date, 0, 8_640_000_000_000_000) || !within(row.amountCents, 1)) {
      throw new RangeError('支出记录的编号、日期或金额无效。');
    }
    if (row.date < historyFrom || row.date >= to) continue;
    const prior = unique.get(row.id);
    if (prior && (prior.date !== row.date || prior.amountCents !== row.amountCents
      || prior.accountId !== row.accountId || prior.categoryId !== row.categoryId)) {
      throw new RangeError('同一支出编号对应多条不同记录。');
    }
    unique.set(row.id, row);
  }
  return [...unique.values()].sort(newestFirst);
}

function summary() {
  return { amountCents: 0, transactionIds: [] as string[] };
}

function record(total: ReturnType<typeof summary>, row: SpendingExpense) {
  total.amountCents += row.amountCents;
  if (!Number.isSafeInteger(total.amountCents)) throw new RangeError('月度支出超出安全整数分范围。');
  if (total.transactionIds.length < 3) total.transactionIds.push(row.id);
}

/** Compute candidates without reading the clock or writing to the ledger. */
export function detectSpendingAlerts(input: {
  month: string;
  settings: SpendingAlertSettings;
  expenses: readonly SpendingExpense[];
  budgets: readonly { categoryId: string | null; limitCents: number }[];
}): SpendingAlertCandidate[] {
  const { enabled, largeCents, duplicateMinutes, spikePercent, budgetPercent } = validateSpendingAlertSettings(input.settings);
  const { historyFrom, from, to } = spendingAlertWindow(input.month);
  if (!enabled) return [];
  const rows = expenseRows(input.expenses, historyFrom, to);
  const alerts: SpendingAlertCandidate[] = [];
  const total = summary();
  const categories = new Map<string, ReturnType<typeof summary>>();
  const history = new Map<string, { amount: bigint; counts: Map<number, number> }>();
  const nextByGroup = new Map<string, SpendingExpense>();

  for (const row of rows) {
    const { id, date, accountId, categoryId, amountCents } = row;
    // Pair neighbors only. A run of n identical imports yields at most n - 1 pairs,
    // attributed to the month of the newer transaction even at a month boundary.
    if (duplicateMinutes !== null && date >= from - duplicateMinutes * 60_000) {
      const key = JSON.stringify([accountId, categoryId, amountCents]);
      const next = nextByGroup.get(key);
      if (next && next.date >= from && next.date - date <= duplicateMinutes * 60_000) {
        alerts.push({ kind: 'duplicate', categoryId, amountCents, baselineCents: null, transactionIds: [next.id, id] });
      }
      nextByGroup.set(key, row);
    }

    if (date < from) {
      if (spikePercent !== null && categories.has(categoryId)) {
        const past = history.get(categoryId) ?? { amount: 0n, counts: new Map<number, number>() };
        // The history window covers only three consecutive months, so month indices are unique across New Year.
        const month = new Date(date + BEIJING_OFFSET).getUTCMonth();
        past.counts.set(month, (past.counts.get(month) ?? 0) + 1);
        past.amount += BigInt(amountCents);
        history.set(categoryId, past);
      }
      continue;
    }

    record(total, row);
    const category = categories.get(categoryId) ?? summary();
    record(category, row);
    categories.set(categoryId, category);
    if (largeCents !== null && amountCents >= largeCents) {
      alerts.push({ kind: 'large', categoryId, amountCents, baselineCents: largeCents, transactionIds: [id] });
    }
  }

  if (spikePercent !== null) {
    for (const [categoryId, current] of categories) {
      const past = history.get(categoryId);
      if (current.transactionIds.length < 3 || !past || past.counts.size < 3
        || [...past.counts.values()].some((count) => count < 3)) continue;
      // Compare against the exact unrounded mean. Round down only for the displayed reference.
      if (BigInt(current.amountCents) * 300n >= past.amount * BigInt(spikePercent)) {
        alerts.push({ kind: 'spike', categoryId, ...current, baselineCents: Number(past.amount / 3n) });
      }
    }
  }

  if (budgetPercent !== null) {
    const seen = new Set<string | null>();
    for (const { categoryId, limitCents } of input.budgets) {
      if ((categoryId !== null && !validId(categoryId)) || seen.has(categoryId) || !within(limitCents, 0)) {
        throw new RangeError('预算范围重复或限额无效。');
      }
      seen.add(categoryId);
      const current = categoryId === null ? total : categories.get(categoryId);
      if (current && current.amountCents > 0 && BigInt(current.amountCents) * 100n >= BigInt(limitCents) * BigInt(budgetPercent)) {
        alerts.push({ kind: 'budget', categoryId, ...current, baselineCents: limitCents });
      }
    }
  }
  return alerts;
}
