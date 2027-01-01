import { describe, expect, it } from 'vitest';
import { SpendingHabits, spendingTime } from '../src/spending-habits.js';
import type { Transaction } from '../src/types.js';

const day = 86_400_000;
const start = Date.parse('2024-02-01T00:00:00+08:00');
const end = start + 29 * day;

function bill(date: number, amountCents = 100, extra: Partial<Transaction> = {}): Transaction {
  return { id: String(date), categoryId: 'food', type: 0, date, amountCents, ...extra };
}

function analyze(rows: Transaction[], now = end) {
  const read = new SpendingHabits({ kind: 'month', month: '2024-02' }, now);
  for (const row of rows.sort((a, b) => b.date - a.date)) read.record(row, row.categoryId);
  return read.result();
}

describe('spending habits', () => {
  it('normalizes frequency across a leap February and January and rounds cents half up', () => {
    const result = analyze([
      bill(start, 101),
      bill(start + day),
      bill(end - 1),
      bill(end - 1, 101),
      bill(start - 1),
      bill(start - day - 1),
      bill(start - 31 * day),
      bill(start - 31 * day - 1),
      bill(end),
    ]);
    expect(result.total.current).toEqual({
      amountCents: 402,
      averageCents: 101,
      count: 4,
      weeklyHundredths: 97,
      activeDays: 3,
    });
    expect(result.total.previous).toEqual({
      amountCents: 300,
      averageCents: 100,
      count: 3,
      weeklyHundredths: 68,
      activeDays: 3,
    });
    expect(result.total.change).toEqual({
      amountCents: 102,
      count: 1,
      averageCents: 1,
      weeklyHundredths: 29,
    });
    expect(result.slots.reduce((sum, s) => sum + s.current.amountCents, 0)).toBe(402);
    expect(result.categories[0]?.change).toEqual(result.total.change);
  });

  it.each([
    [0, 'unknown'],
    [1, 'night'],
    [6 * 3600_000 - 1, 'night'],
    [6 * 3600_000, 'morning'],
    [12 * 3600_000, 'afternoon'],
    [18 * 3600_000, 'evening'],
    [day - 1, 'evening'],
  ] as const)('assigns Beijing millisecond %i to exactly one group', (ms, slot) => {
    expect(spendingTime(start + ms).slot).toBe(slot);
  });

  it('respects historical Beijing summer time and never infers hours for date-only imports', () => {
    expect(spendingTime(Date.parse('1969-07-01T12:00:00+08:00')).slot).toBe('afternoon');
    expect(spendingTime(Date.parse('1990-07-01T06:00:00+09:00')).slot).toBe('morning');
    const result = analyze([0, 1, 2, -1, -2, -3].map((d) => bill(start + d * day)));
    expect(result.slots.at(-1)).toMatchObject({
      limitation: 'unknownTime',
      change: null,
      current: { count: 3 },
    });
    expect(result.total.limitation).toBeNull();
  });

  it('keeps previous-only categories and counts refunds on receipt without inflating frequency', () => {
    const result = analyze([
      bill(start - 1, 250, { categoryId: 'old' }),
      bill(start + 1),
      bill(start, 150, { type: 1, isRefund: true }),
      bill(start, 300, { type: 1 }),
      bill(start, 500, { deleted: true }),
    ]);
    expect(result.current.netConsumptionCents).toBe(-50);
    expect(result.previous.netConsumptionCents).toBe(250);
    expect(result.total.current.count).toBe(1);
    expect(result.categories.map((c) => c.id)).toEqual(['category:food', 'category:old']);
    expect(result.categories.every((c) => c.change === null && c.limitation === 'empty')).toBe(
      true,
    );
  });

  it('does not extrapolate partial periods, even with future entries already on the books', () => {
    const result = analyze(
      [0, 1, 2, -1, -2, -3].map((d) => bill(start + d * day)),
      start + day,
    );
    expect(result.total).toMatchObject({
      limitation: 'partial',
      change: null,
      current: { count: 3, weeklyHundredths: null },
    });
    expect(result.current.futureCount).toBe(1);
  });

  it('distinguishes an empty ledger, a single active day and sparse groups', () => {
    expect(analyze([]).total).toMatchObject({
      limitation: 'empty',
      current: { averageCents: null },
    });
    const rows = [0, 1, 2, -1, -2, -3].map((d) => bill(start + d));
    expect(analyze(rows).total.limitation).toBe('sparse');
    const more = analyze([
      ...rows,
      bill(start + day, 99, { categoryId: 'other' }),
      bill(start - day - 1),
    ]);
    expect(more.total.limitation).toBeNull();
    expect(more.categories[0]?.limitation).toBe('sparse');
  });

  it('retains exact integer limits and rejects overflowing categories, totals and refunds', () => {
    const max = Number.MAX_SAFE_INTEGER;
    expect(analyze([bill(start, max - 1), bill(start, 1)]).total.current.averageCents).toBe(
      4503599627370496,
    );
    for (const extra of [{}, { type: 1, isRefund: true }]) {
      expect(() =>
        analyze([bill(start, max, extra), bill(start, 1, { ...extra, categoryId: 'other' })]),
      ).toThrow('安全');
    }
    expect(() => analyze([bill(start, 1.5)])).toThrow('安全');
  });

  it('uses the exact rolling boundary, including a partial calendar day on both ends', () => {
    const read = new SpendingHabits({ kind: 'last30' }, end + 123);
    const bound = end + 123 - 30 * day;
    for (const instant of [end + 123, end + 122, bound, bound - 1])
      read.record(bill(instant), 'food');
    const result = read.result();
    expect(result.current.days).toBe(30);
    expect(result.total).toMatchObject({
      current: { count: 2 },
      previous: { count: 1 },
      change: null,
    });
    expect(() => read.record(bill(end), 'food')).toThrow('倒序');
  });
});
