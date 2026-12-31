/**
 * Statistics service: category share, monthly trend, and the carryover-pool series.
 *
 * ## The one rule that matters
 *
 * Every aggregate goes through the shared `expenseContribution` /
 * `incomeContribution` helpers. A refund is an INCOME-typed row (revised model —
 * it counts as income and no longer reduces expenses), so:
 *
 *   - expense totals and rankings are gross and never negative;
 *   - income figures include refunds.
 * Net consumption is a separate view of that cash flow. It can be negative.
 *
 * Re-deriving that here — even "just for the chart" — is exactly how the numbers on
 * the charts page would drift away from the budget page.
 *
 * ## C3 additions (all additive on the wire)
 *
 * - `categoryShare` also returns `expenseCents` (the gross total under its explicit
 *   name), `expenseCount` (the complete matching expense-row count), and
 *   `refundIncomeCents` (the refund part of income inside the same filtered window).
 *   `netExpenseCents`/`totalCents` keep their historical names for old clients.
 * - `monthlyTrendSeries` returns the points plus the range they cover, and accepts an
 *   `endMonth` anchor. Each point states how much of its income is salary and how much
 *   is refund, so "收入含工资与退款" is data rather than UI copy.
 *
 * ## The pool-series contract
 *
 * `poolTrend` must end at the same value `computeCarryoverPool` returns, so it calls
 * the engine rather than re-walking the ledger. The reference project pins this with
 * a test (`charts_data_test.dart:416`); so does `test/stats.test.ts`.
 */
import {
  AnnualReportCoverage,
  FALLBACK_CATEGORY_COLOR,
  NATURAL_MONTH,
  StatsWindowInputError,
  computeBudgetProjection,
  expenseContribution,
  incomeContribution,
  parseStatsMonth,
  resolveStatsReportWindows,
  type StatsReportPeriod,
  type BudgetAllocation,
  type CycleConfig,
  type Transaction,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { mapLedgerTransactionRow, type LedgerTransactionRow } from './ledger-row-mapping.js';
import { parseAllocationsJson, SalaryService } from './salary-service.js';
import { ReportTotals, safeCents } from './report-totals.js';
import { NotFoundError, ValidationError } from './transaction-errors.js';
import { NetAssetHistoryService } from './net-asset-history-service.js';
import { isSalaryTransaction, salaryCategoryIds } from './salary-classification.js';

export interface CategoryShareItem {
  readonly categoryId: string;
  readonly categoryName: string;
  readonly color: number;
  /** Category amount in cents, including refunds in the income ranking. */
  readonly amountCents: number;
  /** Share of the respective category total, 0..1 (0 when the total is 0). */
  readonly ratio: number;
}

export interface CategoryShareResult {
  readonly items: CategoryShareItem[];
  readonly totalCents: number;
  /**
   * Gross expense in cents — the same number as `totalCents`.
   *
   * `totalCents` is the historical name old clients read; `expenseCents` is the explicit
   * one the statistics page labels 支出. Both stay on the wire so renaming the UI copy
   * never needs a breaking field rename. Refunds are income and never reduce this.
   */
  readonly expenseCents: number;
  /** All matching live type=0 rows, independent of transaction-list pagination. */
  readonly expenseCount: number;
  /** Exact predicates echoed so native clients can detect unsupported filtered reads. */
  readonly accountId: string | null;
  readonly categoryId: string | null;
  /**
   * Refund income inside the filtered window (a SUBSET of income, never an expense offset).
   *
   * Computed with the shared `incomeContribution` on rows flagged `isRefund`, so the
   * subtotal cannot drift from the income rule the charts and budget pages use.
   * Salaries are not part of this window summary (they live in `salary_records` and are
   * reported by the monthly trend, whose `incomeCents` includes them).
   */
  readonly refundIncomeCents: number;
  readonly from: number;
  readonly to: number;
}

export interface MonthlyTrendPoint {
  /** `YYYY-MM` in local time, for the axis label. */
  readonly month: string;
  readonly monthStart: number;
  /**
   * Total income for the month: income transactions **plus recorded salaries**.
   * Refunds are income rows, so they are included here; the refund part is reported
   * separately as `refundIncomeCents`, and the salary part as `salaryIncomeCents`.
   */
  readonly incomeCents: number;
  /** Gross expense in cents; historical name kept for wire compatibility (UI label: 支出). */
  readonly netExpenseCents: number;
  /** The refund-row part of `incomeCents` (already included there, do not add twice). */
  readonly refundIncomeCents: number;
  /** The salary-record part of `incomeCents` (already included there, do not add twice). */
  readonly salaryIncomeCents: number;
  readonly ordinaryIncomeCents: number;
  readonly incomeExcludingRefundsCents: number;
  readonly netConsumptionCents: number;
  readonly surplusCents: number;
}

/**
 * The trend's own range, so a caption can state the real window instead of assuming
 * "the last N months ending today".
 */
export interface MonthlyTrendRange {
  /** First month start (inclusive). */
  readonly from: number;
  /** End of the last month (exclusive). */
  readonly to: number;
  readonly months: number;
  /** `YYYY-MM` of the last point; equals the requested `endMonth` when one was given. */
  readonly endMonth: string;
  /** Display label for the whole range, e.g. `2026-04 – 2026-09`. */
  readonly label: string;
}

export interface MonthlyTrendResult {
  readonly items: MonthlyTrendPoint[];
  readonly range: MonthlyTrendRange;
}

export interface PoolTrendPointDto {
  readonly periodStart: number;
  readonly poolCents: number;
}

export interface StatsServiceOptions {
  readonly now?: () => number;
}

/**
 * Local `YYYY-MM` label for an epoch-ms instant.
 *
 * Note the explicit `(year, monthIndex)` calls below: `new Date(x)` with a SINGLE
 * argument is an epoch, but with TWO arguments it is `(year, monthIndex)`. Passing a
 * single offset to the two-argument form is a real bug that was hit here
 * (`new Date(0)` is 1970 in both readings, but `new Date(0, 0)` means January 1970
 * as well — while `new Date(0, -2)` silently means November of year 0). Keeping two
 * clearly-named helpers prevents that confusion.
 */
function monthLabel(epochMs: number): string {
  const date = new Date(epochMs);
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}`;
}

/** First instant of the month containing `epochMs`, local time. */
function startOfMonthOf(epochMs: number): number {
  const date = new Date(epochMs);
  return new Date(date.getFullYear(), date.getMonth(), 1).getTime();
}

/** First instant of the month `offset` months from `epochMs` (offset may be negative). */
function monthStartOffset(epochMs: number, offset: number): number {
  const date = new Date(epochMs);
  return new Date(date.getFullYear(), date.getMonth() + offset, 1).getTime();
}

/**
 * The anchor month for a trend series: the captured `now`, or the requested `endMonth`.
 *
 * `endMonth` uses the same LOCAL calendar convention as `startOfMonthOf`/
 * `monthStartOffset`, because that is how the trend buckets rows into months. Parsing it
 * through the shared `parseStatsMonth` keeps one `YYYY-MM` rule for the window endpoint
 * and the trend anchor. An invalid month is a 400, never a silent fallback to "now".
 */
function resolveTrendAnchor(now: number, endMonth: string | null): number {
  if (endMonth === null) return now;
  let parsed: { readonly year: number; readonly month: number };
  try {
    parsed = parseStatsMonth(endMonth);
  } catch (error) {
    if (error instanceof StatsWindowInputError) throw new ValidationError(error.message);
    throw error;
  }
  return new Date(parsed.year, parsed.month - 1, 1).getTime();
}

/** Use the receipt's own account and date. Links and splits never move money between windows. */
function breakdown(totals: ReportTotals) {
  const incomeExcludingRefundsCents = safeCents(totals.incomeCents - totals.refundIncomeCents);
  return {
    ordinaryIncomeCents: safeCents(incomeExcludingRefundsCents - totals.salaryIncomeCents),
    incomeExcludingRefundsCents,
    netConsumptionCents: safeCents(totals.expenseCents - totals.refundIncomeCents),
    surplusCents: totals.surplusCents,
  };
}

function trendAmounts(totals: ReportTotals) {
  return {
    incomeCents: totals.incomeCents,
    netExpenseCents: totals.expenseCents, // Historical wire name for gross expense.
    refundIncomeCents: totals.refundIncomeCents,
    salaryIncomeCents: totals.salaryIncomeCents,
    ...breakdown(totals),
  };
}

function change(current: number, previous: number) {
  const deltaCents = safeCents(current - previous);
  // A zero or negative baseline has no meaningful percentage growth.
  return { deltaCents, rate: previous > 0 ? deltaCents / previous : null };
}

function rankedCategories(
  totals: Map<string, number>, totalCents: number, meta: Map<string, { name: string; color: number }>,
): CategoryShareItem[] {
  return [...totals].map(([categoryId, amountCents]) => {
    const info = meta.get(categoryId);
    return {
      categoryId,
      categoryName: info?.name ?? categoryId,
      color: info?.color ?? FALLBACK_CATEGORY_COLOR,
      amountCents,
      ratio: totalCents === 0 ? 0 : amountCents / totalCents,
    };
  }).sort((a, b) => b.amountCents - a.amountCents || a.categoryName.localeCompare(b.categoryName)
    || a.categoryId.localeCompare(b.categoryId));
}

export class StatsService {
  private readonly db: Db;
  private readonly now: () => number;

  constructor(db: Db, options: StatsServiceOptions = {}) {
    this.db = db;
    this.now = options.now ?? (() => Date.now());
  }

  /** Keep long reports bounded by the number of categories, not the number of bills. */
  private *loadTransactions(from?: number, to?: number, accountId?: string, categoryId?: string): IterableIterator<Transaction> {
    const where: string[] = ['deleted = 0'];
    const params: (number | string)[] = [];
    if (accountId !== undefined) { where.push('account_id = ?'); params.push(accountId); }
    if (categoryId !== undefined) { where.push('category_id = ?'); params.push(categoryId); }
    if (from !== undefined) {
      where.push('date >= ?');
      params.push(from);
    }
    if (to !== undefined) {
      where.push('date < ?');
      params.push(to);
    }

    const rows = this.db
      .prepare(
        `SELECT id, type, amount_cents, category_id, date, is_refund
           FROM transactions
          WHERE ${where.join(' AND ')}
          ORDER BY date`,
      )
      .iterate(...params) as IterableIterator<LedgerTransactionRow>;

    for (const row of rows) yield mapLedgerTransactionRow(row);
  }

  private categoryParentMap(): Map<string, string> {
    const parents = new Map<string, string>();
    for (const row of this.db
      .prepare('SELECT id, parent_id FROM categories WHERE parent_id IS NOT NULL')
      .all() as { id: string; parent_id: string }[]) {
      parents.set(row.id, row.parent_id);
    }
    return parents;
  }
  private categoryMeta(): Map<string, { name: string; color: number }> {
    const map = new Map<string, { name: string; color: number }>();
    // Include soft-deleted categories: a historical transaction must still be
    // labelled, exactly as the budget page does.
    for (const row of this.db.prepare('SELECT id, name, color FROM categories').all() as {
      id: string;
      name: string;
      color: number;
    }[]) {
      map.set(row.id, { name: row.name, color: row.color });
    }
    return map;
  }

  /**
   * Per-category gross expense over `[from, to)`, plus the window's refund-income subtotal.
   *
   * Sorted largest first. Exact category/account predicates are shared with the
   * transaction list; refunds remain income, never offsets or inferred attribution.
   */
  categoryShare(from: number, to: number, filters: { accountId?: string; categoryId?: string } = {}): CategoryShareResult {
    if (!Number.isSafeInteger(from) || !Number.isSafeInteger(to) || from < -8_640_000_000_000_000 || to > 8_640_000_000_000_000 || !(from < to)) {
      throw new ValidationError('from/to must be safe integers within the epoch-millisecond range, with from earlier than to.');
    }
    const { accountId, categoryId } = filters;
    for (const [field, id] of Object.entries(filters)) {
      if (id !== undefined && (typeof id !== 'string' || id.trim() === '' || id.length > 128)) {
        throw new ValidationError(`${field} must be a non-empty exact ID (at most 128 characters).`);
      }
    }

    const transactions = this.loadTransactions(from, to, accountId, categoryId);
    const totals = new Map<string, number>();
    let refundIncomeCents = 0;
    let expenseCount = 0;

    for (const txn of transactions) {
      if (txn.type !== 0) {
        // Refunds are income rows. The subtotal goes through the shared income rule, so
        // it can never disagree with the income figures on the trend chart.
        if (txn.isRefund === true) refundIncomeCents += incomeContribution(txn);
        continue;
      }
      expenseCount += 1;
      totals.set(txn.categoryId, (totals.get(txn.categoryId) ?? 0) + expenseContribution(txn));
    }

    const meta = this.categoryMeta();
    const totalCents = [...totals.values()].reduce((sum, value) => sum + value, 0);

    const items = rankedCategories(totals, totalCents, meta);

    return { items, totalCents, expenseCents: totalCents, expenseCount, refundIncomeCents, from, to,
      accountId: accountId ?? null, categoryId: categoryId ?? null };
  }

  /** Reuse the history calculation inside the caller's read transaction and captured clock. */
  private annualAssets(months: readonly { from: number; month: string }[], now: number, accountId?: string) {
    const elapsed = months.filter(month => month.from <= now);
    const last = elapsed.at(-1);
    if (!last || (accountId !== undefined && accountId.trim() !== accountId)) return null;
    try {
      const history = new NetAssetHistoryService(this.db, { now: () => now }).get({
        months: String(elapsed.length), endMonth: last.month,
        ...(accountId === undefined ? {} : { accountId }),
      });
      const { opening, closing, changeCents, complete } = history;
      return { opening, closing, changeCents, complete };
    } catch (error) {
      // A deleted account still has historical bills, but no current balance scope.
      if (error instanceof NotFoundError) return null;
      throw error;
    }
  }

  /** One SQLite snapshot for the two periods, both rankings and all chart columns. */
  report(period: StatsReportPeriod, accountId?: string) {
    if (accountId !== undefined && (accountId.trim() === '' || accountId.length > 128)) {
      throw new ValidationError('accountId must be a single non-empty exact ID.');
    }
    const { window, previousWindow, months, trendTruncated } = resolveStatsReportWindows(period, this.now());
    return this.db.transaction(() => {
      const current = new ReportTotals();
      const previous = new ReportTotals();
      const coverage = period.kind === 'year' ? new AnnualReportCoverage(window) : null;
      const buckets = months.map((month) => ({ ...month, totals: new ReportTotals() }));
      const expenses = new Map<string, number>();
      const incomes = new Map<string, number>();
      const from = Math.min(previousWindow.from, buckets[0]?.from ?? window.from);
      const to = Math.max(window.to, buckets.at(-1)?.to ?? window.to);

      function record(date: number, income: number, expense: number, refund: number, salary: number) {
        coverage?.record(date);
        if (date >= window.from && date < window.to) {
          current.add(income, expense, refund, salary);
        } else if (date >= previousWindow.from && date < previousWindow.to) {
          previous.add(income, expense, refund, salary);
        }
        const bucket = buckets.find((point) => date >= point.from && date < point.to);
        bucket?.totals.add(income, expense, refund, salary);
      }

      let expenseCount = 0;
      let incomeCount = 0;
      const salaryCategories = salaryCategoryIds(this.db);
      for (const txn of this.loadTransactions(from, to, accountId)) {
        const income = incomeContribution(txn);
        const expense = expenseContribution(txn);
        record(txn.date, income, expense, txn.isRefund ? income : 0, isSalaryTransaction(txn, salaryCategories) ? income : 0);
        if (txn.date < window.from || txn.date >= window.to) continue;
        if (txn.type === 0) {
          expenseCount++;
          expenses.set(txn.categoryId, (expenses.get(txn.categoryId) ?? 0) + expense);
        } else {
          incomeCount++;
          incomes.set(txn.categoryId, (incomes.get(txn.categoryId) ?? 0) + income);
        }
      }
      for (const salary of this.salaries().listInWindow(from, to, accountId)) {
        record(salary.date, salary.amountCents, 0, 0, salary.amountCents);
      }

      const meta = this.categoryMeta();
      const categorizedIncomeCents = [...incomes.values()].reduce((sum, cents) => safeCents(sum + cents), 0);
      return {
        accountId: accountId ?? null, window, previousWindow,
        ...(coverage ? { annual: {
          ...coverage.metrics(current.incomeCents, current.expenseCents),
          netAssets: this.annualAssets(months, window.calculatedAt, accountId),
        } } : {}),
        summary: { ...current, ...breakdown(current), expenseCount, incomeCount, categorizedIncomeCents },
        previous: { ...previous, ...breakdown(previous) },
        changes: {
          income: change(current.incomeCents, previous.incomeCents),
          expense: change(current.expenseCents, previous.expenseCents),
          surplus: change(current.surplusCents, previous.surplusCents),
        },
        expenseCategories: rankedCategories(expenses, current.expenseCents, meta),
        incomeCategories: rankedCategories(incomes, categorizedIncomeCents, meta),
        trend: {
          truncated: trendTruncated,
          items: buckets.map(({ totals, ...point }) => ({ ...point, ...trendAmounts(totals) })),
        },
      };
    })();
  }

  /**
   * Income and gross expense per month for the last `months` months, ending with the
   * current one (or with `endMonth` when it is supplied).
   *
   * Months with no activity are included with zeros — a gap in the axis would make
   * the chart lie about continuity.
   *
   * Income is **transactions plus salary records**. Salaries live in their own table
   * (they carry an allocation snapshot rather than a category), so aggregating the
   * ledger alone reported an income of 0 for a month whose only income was a recorded
   * salary. Every screen that shows "income" must agree, and the home dashboard reads
   * this same method, so the rule lives here rather than being patched per screen.
   * Refunds are income rows, so they are part of `incomeCents` too; both parts are
   * reported explicitly (`salaryIncomeCents`, `refundIncomeCents`) so a caption can say
   * 收入含工资与退款 without the client re-deriving them.
   *
   * Deliberately NOT folded into `categoryShare`: a salary has no category, and
   * inventing one would misreport the composition of spending. If you are looking at
   * `categoryShare` and wondering why salary income is missing, that is this comment.
   *
   * `endMonth` (`YYYY-MM`) anchors a historical trend; omitting it keeps the original
   * current-month behaviour. Use `monthlyTrendSeries` when the caller also needs the
   * range the series actually covers.
   */
  monthlyTrend(months = 6, endMonth: string | null = null): MonthlyTrendPoint[] {
    return this.monthlyTrendSeries(months, endMonth).items;
  }

  /** `monthlyTrend` plus the range the points actually cover, for a truthful caption. */
  monthlyTrendSeries(months = 6, endMonth: string | null = null): MonthlyTrendResult {
    if (!Number.isFinite(months)) {
      throw new ValidationError('months must be a number.');
    }
    const safeMonths = Math.min(Math.max(Math.trunc(months), 1), 36);
    const anchor = resolveTrendAnchor(this.now(), endMonth);

    const buckets = new Map<number, ReportTotals>();
    for (let offset = safeMonths - 1; offset >= 0; offset -= 1) {
      buckets.set(monthStartOffset(anchor, -offset), new ReportTotals());
    }

    const firstStart = monthStartOffset(anchor, -(safeMonths - 1));
    const lastStart = monthStartOffset(anchor, 0);
    const end = monthStartOffset(lastStart, 1);

    // Read the two income sources from one snapshot, just like the scoped report.
    this.db.transaction(() => {
      const salaryCategories = salaryCategoryIds(this.db);
      for (const txn of this.loadTransactions(firstStart, end)) {
        const income = incomeContribution(txn);
        buckets.get(startOfMonthOf(txn.date))?.add(income, expenseContribution(txn), txn.isRefund ? income : 0, isSalaryTransaction(txn, salaryCategories) ? income : 0);
      }
      for (const salary of this.salaries().listInWindow(firstStart, end)) {
        buckets.get(startOfMonthOf(salary.date))?.add(salary.amountCents, 0, 0, salary.amountCents);
      }
    })();

    const items = Array.from(buckets, ([monthStart, totals]) => ({
      month: monthLabel(monthStart), monthStart, ...trendAmounts(totals),
    }));

    return {
      items,
      range: {
        from: firstStart,
        to: end,
        months: items.length,
        endMonth: monthLabel(lastStart),
        label: `${monthLabel(firstStart)} – ${monthLabel(lastStart)}`,
      },
    };
  }

  /** The salary service, sharing this service's injected clock. */
  private salaries(): SalaryService {
    return new SalaryService(this.db, { now: this.now });
  }

  private cycleConfig(): CycleConfig {
    // Reuse the salary service's settings reader so the cycle definition has exactly
    // one implementation.
    const day = this.salaries().getCycleStartDay();
    return day === undefined ? NATURAL_MONTH : { kind: 'start-day', day };
  }

  private loadAllocations(): BudgetAllocation[] {
    const rows = this.db
      .prepare(
        `SELECT id, salary_record_id, date, allocations_json
           FROM budget_allocations
          WHERE deleted = 0
          ORDER BY date DESC, updated_at DESC`,
      )
      .all() as {
      id: string;
      salary_record_id: string;
      date: number;
      allocations_json: string;
    }[];

    return rows.map((row) => ({
      id: row.id,
      salaryRecordId: row.salary_record_id,
      date: row.date,
      allocations: parseAllocationsJson(row.allocations_json),
    }));
  }

  /**
   * The carryover pool over time, plus the engine's current value.
   *
   * `current` is computed by `computeCarryoverPool` — the same call the budget page
   * makes — and is asserted equal to the last series point in tests. Keeping both in
   * one response makes that contract checkable from the client too.
   */
  poolTrend(): {
    points: PoolTrendPointDto[];
    currentCents: number;
    cycle: CycleConfig;
  } {
    const allocations = this.loadAllocations();
    const transactions = [...this.loadTransactions()];
    const cycle = this.cycleConfig();
    const parentByCategoryId = this.categoryParentMap();

    const projection = computeBudgetProjection({
      allocationsDesc: allocations,
      transactions,
      cycle,
      parentByCategoryId,
    });

    return { points: projection.poolTrend, currentCents: projection.carryoverPoolCents, cycle };
  }

  /** Months available for the range picker: the range that has any activity. */
  availableRange(): { earliest: number | null; latest: number | null } {
    const row = this.db
      .prepare(
        'SELECT MIN(date) AS minDate, MAX(date) AS maxDate FROM transactions WHERE deleted = 0',
      )
      .get() as { minDate: number | null; maxDate: number | null };
    return { earliest: row.minDate, latest: row.maxDate };
  }
}

export { startOfMonthOf, monthLabel, monthStartOffset };
