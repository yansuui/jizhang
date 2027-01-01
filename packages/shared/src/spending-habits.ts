import { expenseContribution, incomeContribution, type Transaction } from './types.js';
import {
  ledgerDayTime,
  resolveStatsReportWindows,
  StatsWindowInputError,
  type StatsReportPeriod,
  type StatsReportWindow,
} from './stats-window.js';

const DAY = 86_400_000;
const slots = {
  night: '凌晨 · 0–6 时',
  morning: '上午 · 6–12 时',
  afternoon: '下午 · 12–18 时',
  evening: '晚间 · 18–24 时',
  unknown: '零点 · 时刻待核对',
} as const;

function safe(value: number): number {
  if (!Number.isSafeInteger(value) || value < 0) {
    throw new StatsWindowInputError('INVALID_RANGE', '统计金额或笔数超出安全范围，请缩小区间。');
  }
  return value;
}

// Half-up, including at the safe integer limit. Do not multiply a cent value as a double.
function rounded(numerator: bigint, divisor: number): number {
  const denominator = BigInt(divisor);
  return safe(Number((numerator + denominator / 2n) / denominator));
}

function sample() {
  return { amountCents: 0, count: 0, activeDays: 0, lastDay: NaN };
}

type Sample = ReturnType<typeof sample>;
type Side = 'current' | 'previous';

function record(value: Sample, amount: number, day: number) {
  value.amountCents = safe(value.amountCents + amount);
  value.count++;
  if (value.lastDay !== day) {
    value.lastDay = day;
    value.activeDays++;
  }
}

function period(window: StatsReportWindow) {
  return {
    days: Math.round((window.to - window.from) / DAY),
    complete: window.to <= window.calculatedAt,
    futureCount: 0,
    refundIncomeCents: 0,
  };
}

function metrics({ amountCents, count, activeDays }: Sample, range: ReturnType<typeof period>) {
  return {
    amountCents,
    count,
    activeDays,
    averageCents: count ? rounded(BigInt(amountCents), count) : null,
    weeklyHundredths: range.complete ? rounded(BigInt(count) * 700n, range.days) : null,
  };
}

function group(id: string, title: string) {
  return { id, title, current: sample(), previous: sample() };
}

export type SpendingHabitLimitation = 'empty' | 'partial' | 'sparse' | 'unknownTime';

/** Date-only imports also use midnight. Never treat that ambiguous instant as nightlife. */
export function spendingTime(date: number) {
  const { day, time } = ledgerDayTime(date);
  const slot =
    time === 0
      ? 'unknown'
      : time < 6 * 3_600_000
        ? 'night'
        : time < 12 * 3_600_000
          ? 'morning'
          : time < 18 * 3_600_000
            ? 'afternoon'
            : 'evening';
  return { day, slot };
}

/** One pass, newest first. Retain one running sample per category and clock interval. */
export class SpendingHabits {
  readonly window: StatsReportWindow;
  readonly previousWindow: StatsReportWindow;
  private readonly periods;
  private readonly total = group('all', '全部支出');
  private readonly categories = new Map<string, ReturnType<typeof group>>();
  private readonly times = new Map(
    Object.entries(slots).map(([id, name]) => [id, group(id, name)]),
  );
  private lastDate = Infinity;

  constructor(selection: StatsReportPeriod, now: number) {
    const { window, previousWindow } = resolveStatsReportWindows(selection, now);
    this.window = window;
    this.previousWindow = previousWindow;
    this.periods = { current: period(window), previous: period(previousWindow) };
  }

  record(row: Transaction, categoryName: string) {
    if (row.deleted || row.date < this.previousWindow.from || row.date >= this.window.to) return;
    if (!Number.isSafeInteger(row.date) || row.date > this.lastDate) {
      throw new StatsWindowInputError('INVALID_RANGE', '请按账单时间倒序读取消费记录。');
    }
    this.lastDate = row.date;
    const side: Side = row.date >= this.window.from ? 'current' : 'previous';
    const range = this.periods[side];
    if (row.type !== 0) {
      if (row.isRefund)
        range.refundIncomeCents = safe(range.refundIncomeCents + safe(incomeContribution(row)));
      return;
    }
    const amount = safe(expenseContribution(row));
    const { day, slot } = spendingTime(row.date);
    const category =
      this.categories.get(row.categoryId) ?? group('category:' + row.categoryId, categoryName);
    this.categories.set(row.categoryId, category);
    if (row.date > this.window.calculatedAt) range.futureCount++;
    record(this.total[side], amount, day);
    record(category[side], amount, day);
    record(this.times.get(slot)![side], amount, day);
    return { side, slot, category: category.id };
  }

  result() {
    const describe = ({ id, title, current, previous }: ReturnType<typeof group>) => {
      const a = metrics(current, this.periods.current);
      const b = metrics(previous, this.periods.previous);
      let limitation: SpendingHabitLimitation | null = null;
      if (!a.count || !b.count) limitation = 'empty';
      else if (id === 'unknown') limitation = 'unknownTime';
      else if (a.weeklyHundredths == null || b.weeklyHundredths == null) limitation = 'partial';
      else if (Math.min(a.count, b.count) < 3 || Math.min(a.activeDays, b.activeDays) < 2)
        limitation = 'sparse';
      return {
        id,
        title,
        current: a,
        previous: b,
        limitation,
        change: limitation
          ? null
          : {
              amountCents: a.amountCents - b.amountCents,
              count: a.count - b.count,
              weeklyHundredths: a.weeklyHundredths! - b.weeklyHundredths!,
              averageCents: a.averageCents! - b.averageCents!,
            },
      };
    };
    const summary = (side: Side) => ({
      ...this.periods[side],
      netConsumptionCents: this.total[side].amountCents - this.periods[side].refundIncomeCents,
    });
    return {
      window: this.window,
      previousWindow: this.previousWindow,
      current: summary('current'),
      previous: summary('previous'),
      total: describe(this.total),
      categories: [...this.categories.values()]
        .map(describe)
        .sort(
          (a, b) =>
            b.current.amountCents - a.current.amountCents ||
            b.previous.amountCents - a.previous.amountCents ||
            (a.id < b.id ? -1 : a.id > b.id ? 1 : 0),
        ),
      slots: [...this.times.values()].map(describe),
    };
  }
}
