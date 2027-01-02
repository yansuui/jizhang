import { createHash } from 'node:crypto';
import { StatsWindowInputError } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { reviewDays } from './ledger-entries.js';
import { MonthlyBudgetService } from './monthly-budget-service.js';
import { safeCents } from './report-totals.js';
import { statsFilter } from './stats-filter.js';
import { StatsService, type CategoryShareItem } from './stats-service.js';
import { ConflictError, ValidationError } from './transaction-errors.js';

type Fields = Record<string, unknown>;

function largestChanges(current: CategoryShareItem[], previous: CategoryShareItem[]) {
  // Include categories that disappeared this month. A current-only ranking would lose them.
  const rows = new Map(
    previous.map(({ categoryId, categoryName, amountCents }) => [
      categoryId,
      { categoryId, categoryName, amountCents: 0, previousCents: amountCents },
    ]),
  );
  for (const { categoryId, categoryName, amountCents } of current) {
    rows.set(categoryId, {
      categoryId,
      categoryName,
      amountCents,
      previousCents: rows.get(categoryId)?.previousCents ?? 0,
    });
  }
  return [...rows.values()]
    .map((row) => ({ ...row, deltaCents: safeCents(row.amountCents - row.previousCents) }))
    .filter((row) => row.deltaCents !== 0)
    .sort(
      (a, b) =>
        Math.abs(b.deltaCents) - Math.abs(a.deltaCents) || a.categoryId.localeCompare(b.categoryId),
    )
    .slice(0, 3);
}

// Only existing occurrences belong in the review. Never generate due items here.
// Use the schedule for unresolved items and the actual posting date for a live expense.
function fixedExpenseCounts(db: Db, from: number, to: number, accountId?: string) {
  return db.prepare(`
    SELECT COUNT(*) FILTER (WHERE o.status='pending' AND o.planned_date>=@from AND o.planned_date<@to) AS pendingCount,
           COUNT(*) FILTER (WHERE o.status='confirmed' AND t.id IS NULL
             AND o.planned_date>=@from AND o.planned_date<@to) AS missingCount,
           COUNT(DISTINCT t.id) FILTER (WHERE t.date>=@from AND t.date<@to) AS postedCount
      FROM recurring_occurrences o
      LEFT JOIN transactions t ON o.status='confirmed' AND t.id=o.transaction_id
        AND t.type=0 AND t.deleted=0 AND t.is_refund=0 AND t.account_id=o.account_id
     WHERE o.deleted=0 AND o.type=0 AND (@account IS NULL OR o.account_id=@account)
  `).get({ from, to, account: accountId ?? null }) as {
    pendingCount: number; missingCount: number; postedCount: number;
  };
}

/** Read the two natural months, daily totals and budget using one clock and SQLite snapshot. */
export function monthlyReportFacts(db: Db, now: number, filter: Fields) {
  if (typeof filter.month !== 'string' || 'kind' in filter)
    throw new ValidationError('请指定月报月份。');
  const month = filter.month;
  const { period, accountId } = statsFilter({ ...filter, kind: 'month' });
  const options = { now: () => now };
  const stats = new StatsService(db, options);
  return db.transaction(() => {
    let report: ReturnType<StatsService['report']>;
    try {
      report = stats.report(period, accountId);
    } catch (error) {
      if (error instanceof StatsWindowInputError) throw new ValidationError(error.message);
      throw error;
    }
    const { window, previousWindow, summary, previous, changes } = report;
    const days = reviewDays(db, window, accountId);
    const peak = days
      .filter((day) => day.expenseCents > 0)
      .sort((a, b) => b.expenseCents - a.expenseCents || a.day.localeCompare(b.day))[0];
    const budget =
      accountId === undefined
        ? new MonthlyBudgetService(db, options).deviations(month, report)
        : null;
    const phase = now >= window.to ? 'closed' : now < window.from ? 'future' : 'open';
    const comparable =
      phase === 'closed' &&
      days.length > 0 &&
      (previous.incomeCents > 0 || previous.expenseCents > 0);
    const categoryChanges = comparable
      ? largestChanges(
          report.expenseCategories,
          stats.categoryShare(
            previousWindow.from,
            previousWindow.to,
            accountId === undefined ? {} : { accountId },
          ).items,
        )
      : [];
    return {
      month,
      accountId: report.accountId,
      window,
      previousWindow,
      summary,
      previous,
      changes,
      phase,
      comparable,
      activeDays: days.length,
      peakDay: peak ? { day: peak.day, expenseCents: peak.expenseCents } : null,
      budget,
      fixedExpenses: fixedExpenseCounts(db, window.from, window.to, accountId),
      categoryChanges,
    };
  })();
}

export class MonthlyReportService {
  constructor(
    private readonly db: Db,
    private readonly userId: string,
    private readonly now = Date.now,
  ) {}

  read(filter: Fields) {
    const facts = monthlyReportFacts(this.db, this.now(), filter);
    const { window, previousWindow, ...values } = facts;
    // A second read of the same facts must not invalidate a confirmation just because time passed.
    const revision = createHash('sha256')
      .update(JSON.stringify([this.userId, previousWindow.from, window.from, window.to, values]))
      .digest('hex');
    return { userId: this.userId, revision, ...facts };
  }

  confirmed({ expectedUserId, revision, ...filter }: Fields) {
    if (
      typeof expectedUserId !== 'string' ||
      !expectedUserId ||
      typeof revision !== 'string' ||
      !revision
    ) {
      throw new ValidationError('请核对账号和月报版本。');
    }
    if (expectedUserId !== this.userId) throw new ConflictError('登录账号已变化，请重新打开月报。');
    const report = this.read(filter);
    if (report.revision !== revision) throw new ConflictError('收支或预算已变化，请重新读取月报。');
    if (!report.activeDays || report.phase === 'future')
      throw new ValidationError('该月暂无可选读的收支。');
    return report;
  }
}
