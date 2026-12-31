import { describe, expect, it } from 'vitest';
import {
  DEFAULT_SPENDING_ALERT_SETTINGS as defaults, detectSpendingAlerts, spendingAlertWindow,
  validateSpendingAlertSettings, type SpendingAlertSettings, type SpendingExpense,
} from '../src/spending-alerts.js';

const month = '2027-01';
const start = Date.parse('2027-01-01T00:00:00+08:00');
const end = Date.parse('2027-02-01T00:00:00+08:00');
const minute = 60_000;
const max = Number.MAX_SAFE_INTEGER;

function expense(id: string, amountCents: number, date = start, categoryId = 'food', accountId = 'cash'): SpendingExpense {
  return { id, amountCents, date, categoryId, accountId };
}

function detect(expenses: SpendingExpense[], settings: Partial<SpendingAlertSettings> = {},
  budgets: { categoryId: string | null; limitCents: number }[] = []) {
  return detectSpendingAlerts({ month, expenses, settings: { ...defaults, ...settings }, budgets });
}

function sample(offset: number, total: number) {
  const day = Date.UTC(2027, offset, 1) - 8 * 3_600_000;
  return [1, 2, total - 3].map((cents, i) => expense(offset + ':' + i, cents, day + i));
}

describe('spending alert controls', () => {
  it('defaults to four enabled rules, copies validated settings and accepts boundary values', () => {
    expect(defaults).toEqual({ enabled: true, largeCents: 100_000, duplicateMinutes: 5, spikePercent: 200, budgetPercent: 80 });
    expect(validateSpendingAlertSettings(defaults)).not.toBe(defaults);
    for (const values of [
      { enabled: true, largeCents: 1, duplicateMinutes: 1, spikePercent: 101, budgetPercent: 1 },
      { enabled: true, largeCents: max, duplicateMinutes: 60, spikePercent: 1_000, budgetPercent: 100 },
      { enabled: false, largeCents: null, duplicateMinutes: null, spikePercent: null, budgetPercent: null },
    ]) expect(validateSpendingAlertSettings(values)).toEqual(values);
  });

  it('rejects malformed, incomplete, extra, fractional or out-of-range settings', () => {
    for (const bad of [null, [], {}, 0, { ...defaults, typo: 1 }, { ...defaults, enabled: 1 },
      { ...defaults, budgetPercent: undefined }, { ...defaults, largeCents: '12' },
      { ...defaults, duplicateMinutes: 1.5 }, { ...defaults, spikePercent: 100 },
      { ...defaults, largeCents: 0 }, { ...defaults, largeCents: max + 1 },
      { ...defaults, duplicateMinutes: 0 }, { ...defaults, duplicateMinutes: 61 },
      { ...defaults, spikePercent: 1_001 }, { ...defaults, budgetPercent: 0 }, { ...defaults, budgetPercent: 101 },
    ]) expect(() => validateSpendingAlertSettings(bad)).toThrow(RangeError);
  });

  it('uses the Beijing calendar for both history and target month, even in leap years', () => {
    expect(spendingAlertWindow(month)).toEqual({
      historyFrom: Date.parse('2026-10-01T00:00:00+08:00'), from: start, to: end,
    });
    expect(spendingAlertWindow('2028-02').to).toBe(Date.parse('2028-03-01T00:00:00+08:00'));
    expect(spendingAlertWindow('2000-01').historyFrom).toBe(Date.parse('1999-10-01T00:00:00+08:00'));
    for (const bad of ['1999-12', '2026-13', '2027-1', '2027-01-01']) {
      expect(() => spendingAlertWindow(bad)).toThrow(RangeError);
    }
  });
});

describe('individual spending alerts', () => {
  it('includes the exact threshold and the final millisecond of booked expenses, with no history leakage', () => {
    const rows = [expense('before', 100_001, start - 1), expense('first', 100_000), expense('low', 99_999),
      expense('last', 100_010, end - 1), expense('after', 100_011, end)];
    expect(detect(rows)).toEqual([
      { kind: 'large', amountCents: 100_010, baselineCents: 100_000, categoryId: 'food', transactionIds: ['last'] },
      { kind: 'large', amountCents: 100_000, baselineCents: 100_000, categoryId: 'food', transactionIds: ['first'] },
    ]);
    expect(detect(rows, { largeCents: null })).toEqual([]);
  });

  it('matches both sides of a month boundary once and includes the exact minute threshold', () => {
    const rows = [expense('new', 32), expense('old', 32, start - 5 * minute),
      expense('history', 32, start - 6 * minute), expense('late', 32, start + 5 * minute + 1)];
    expect(detect(rows)).toEqual([
      { kind: 'duplicate', amountCents: 32, baselineCents: null, categoryId: 'food', transactionIds: ['new', 'old'] },
    ]);
    expect(detect(rows, { duplicateMinutes: 4 })).toEqual([]);
    expect(detect(rows, { duplicateMinutes: null })).toEqual([]);
  });

  it('requires the same account, category and exact amount without delimiter collisions', () => {
    const rows = [expense('one', 11, start, 'a:b', 'c'), expense('two', 11, start, 'b', 'c:a'),
      expense('three', 11, start, 'a:b', 'd'), expense('four', 12, start, 'a:b', 'c'),
      expense('five', 11, start, 'other', 'c')];
    expect(detect(rows)).toEqual([]);
  });

  it('pairs adjacent distinct ids without quadratic growth, independent of input order or repeated reads', () => {
    const rows = [expense('c', 123), expense('b', 123), expense('a', 123), expense('b', 123)];
    const original = rows.map((e) => ({ ...e }));
    const alerts = detect(rows);
    expect(rows).toEqual(original);
    expect(detect([...rows].reverse())).toEqual(alerts);
    expect(alerts.map((a) => a.transactionIds)).toEqual([['a', 'b'], ['b', 'c']]);
    expect(detect(Array.from({ length: 1_000 }, (_, i) => expense(String(i), 42)))).toHaveLength(999);
  });
});

describe('category spikes and budget risks', () => {
  const history = [...sample(-3, 301), ...sample(-2, 300), ...sample(-1, 300)];
  const current = sample(0, 601);

  it('compares unrounded monthly averages while displaying only integer cents and recent originals', () => {
    expect(detect([...history, ...sample(0, 600)])).toEqual([]);
    expect(detect([...history, ...current])).toEqual([
      { kind: 'spike', categoryId: 'food', amountCents: 601, baselineCents: 300, transactionIds: ['0:2', '0:1', '0:0'] },
    ]);
    expect(detect([...history, ...current], { spikePercent: 201 })).toEqual([]);
    expect(detect([...history, ...current], { spikePercent: null })).toEqual([]);
    expect(detect([...sample(-3, 300), ...history.slice(3), ...sample(0, 600)])).toHaveLength(1);
  });

  it('needs three entries in each of four consecutive months for that exact category', () => {
    const all = [...history, ...current];
    for (const i of [0, 3, 6, 9]) {
      const sparse = all.map((row, index) => index === i ? { ...row, categoryId: 'other' } : row);
      expect(detect([...sample(-4, 300), ...sparse])).toEqual([]);
    }
    expect(detect([...sample(-4, 300), ...sample(-3, 300), ...sample(-1, 300), ...current])).toEqual([]);
  });

  it('matches budget equality, includes each original once and restricts category drilldowns to recent rows', () => {
    const rows = [expense('older', 10, start - 1), expense('first', 10), expense('second', 20, start + 1),
      expense('third', 30, start + 2), expense('fourth', 20, start + 3), expense('fourth', 20, start + 3),
      expense('train', 120, start + 4, 'travel')];
    const budgets = [{ categoryId: null, limitCents: 250 }, { categoryId: 'food', limitCents: 100 },
      { categoryId: 'other', limitCents: 0 }];
    const alerts = detect(rows, { duplicateMinutes: null }, budgets);
    expect(alerts).toHaveLength(2);
    expect(alerts).toContainEqual({ kind: 'budget', categoryId: null, amountCents: 200, baselineCents: 250,
      transactionIds: ['train', 'fourth', 'third'] });
    expect(alerts).toContainEqual({ kind: 'budget', categoryId: 'food', amountCents: 80, baselineCents: 100,
      transactionIds: ['fourth', 'third', 'second'] });
    expect(detect(rows, { duplicateMinutes: null, budgetPercent: 81 }, budgets)).toEqual([]);
  });

  it('distinguishes an explicit zero budget with expenses from an empty or unconfigured budget', () => {
    const budgets = [{ categoryId: null, limitCents: 0 }];
    expect(detect([], {}, budgets)).toEqual([]);
    expect(detect([expense('one', 1)])).toEqual([]);
    expect(detect([expense('one', 1)], {}, budgets)).toEqual([
      { kind: 'budget', categoryId: null, amountCents: 1, baselineCents: 0, transactionIds: ['one'] },
    ]);
  });

  it('preserves the last cent at safe integer limits for both history and budgets', () => {
    const budgets = [{ categoryId: null, limitCents: max }];
    const below = 7_205_759_403_792_792;
    expect(detect([expense('x', below)], { largeCents: null }, budgets)).toEqual([]);
    expect(detect([expense('x', below + 1)], { largeCents: null }, budgets)).toHaveLength(1);
    const past = [-3, -2, -1].flatMap((offset) => sample(offset, (max - 1) / 2));
    expect(detect([...past, ...sample(0, max - 2)], { largeCents: null })).toEqual([]);
    expect(detect([...past, ...sample(0, max - 1)], { largeCents: null })[0]?.baselineCents).toBe((max - 1) / 2);
  });

  it('supports global and per-rule disabling without mutating existing settings', () => {
    const rows = [...history, ...current, expense('extra', 100_000), expense('another', 100_000)];
    const budgets = [{ categoryId: null, limitCents: 0 }];
    expect(new Set(detect(rows, {}, budgets).map((a) => a.kind))).toEqual(new Set(['large', 'duplicate', 'spike', 'budget']));
    expect(detect(rows, { enabled: false }, budgets)).toEqual([]);
    expect(detect(rows, { largeCents: null, duplicateMinutes: null, spikePercent: null, budgetPercent: null }, budgets)).toEqual([]);
    expect(detect(rows, { budgetPercent: null }, budgets).some((a) => a.kind === 'budget')).toBe(false);
  });

  it('rejects malformed inputs, conflicting ids and unsafe totals instead of rounding or double counting', () => {
    for (const row of [expense('a', 0), expense('a', -1), expense('a', 1.5), expense('a', max + 1),
      expense('a', 1, NaN), expense('a', 1, start + 0.5), expense('', 1), expense('a', 1, start, '')]) {
      expect(() => detect([row])).toThrow(RangeError);
    }
    expect(() => detect([expense('a', 1), expense('a', 2)])).toThrow(RangeError);
    expect(() => detect([expense('a', max), expense('b', 1)])).toThrow(RangeError);
    for (const limitCents of [-1, 0.5, max + 1]) {
      expect(() => detect([], {}, [{ categoryId: null, limitCents }])).toThrow(RangeError);
    }
    const budget = { categoryId: 'food', limitCents: 1 };
    expect(() => detect([], {}, [budget, budget])).toThrow(RangeError);
  });
});
