import {
  parseStatsMonth,
  resolveStatsWindow,
  spendingHealth,
  StatsWindowInputError,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { reviewDays } from './ledger-entries.js';
import { MonthlyBudgetService } from './monthly-budget-service.js';
import { NetAssetHistoryService } from './net-asset-history-service.js';
import { ReportTotals } from './report-totals.js';
import { ValidationError } from './transaction-errors.js';

/** A single snapshot across the calendar, each month's budget and the asset-history replay. */
export function readSpendingHealth(
  db: Db,
  userId: string,
  now: number,
  query: Record<string, unknown>,
) {
  const month = query['month'];
  if (typeof month !== 'string' || Object.keys(query).length !== 1) {
    throw new ValidationError('消费健康度仅接受一个月份，按个人账本全部账户核对。');
  }
  try {
    const end = resolveStatsWindow('month', month, now, 'Asia/Shanghai');
    if (now < end.from) throw new ValidationError('请选择已经开始的月份。');
    const parsed = parseStatsMonth(month);
    const months = Math.min(6, (parsed.year - 2000) * 12 + parsed.month);
    const clock = { now: () => now };
    return db.transaction(() => {
      const history = new NetAssetHistoryService(db, clock).get({
        months: String(months),
        endMonth: month,
      });
      const budgets = new MonthlyBudgetService(db, clock);
      // The current asset point stops at now. Like the monthly report, cash flow includes
      // every booked item through the end of the selected month, including future dates.
      const days = reviewDays(db, { from: history.from, to: end.to });
      const facts = history.points.map((point, index) => {
        const opening = history.points[index - 1] ?? history.opening;
        const totals = new ReportTotals();
        let activeDays = 0;
        for (const day of days) {
          if (day.day.slice(0, 7) !== point.month) continue;
          totals.add(day.incomeCents, day.expenseCents, day.refundIncomeCents, 0);
          activeDays++;
        }
        const { incomeCents, expenseCents, refundIncomeCents } = totals;
        return {
          month: point.month,
          from: opening.at + 1,
          to: point.month === month ? end.to : point.at + 1,
          activeDays,
          incomeCents,
          expenseCents,
          refundIncomeCents,
          limitCents:
            budgets.limits(point.month).find((limit) => limit.categoryId === null)?.limitCents ??
            null,
          debt: history.contributions.length
            ? {
                openingCents: opening.liabilitiesCents,
                closingCents: point.liabilitiesCents,
              }
            : null,
        };
      });
      return {
        userId,
        month,
        calculatedAt: now,
        timeZone: history.timeZone,
        basis: history.basis,
        liabilitiesComplete: history.complete,
        points: spendingHealth(facts, now),
      };
    })();
  } catch (error) {
    if (error instanceof StatsWindowInputError || error instanceof RangeError)
      throw new ValidationError(error.message);
    throw error;
  }
}
