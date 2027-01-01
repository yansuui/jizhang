import { describe, expect, it } from 'vitest';
import { spendingHealth, type SpendingHealthMonth } from '../src/index.js';

const edge = Date.parse('2024-03-01T00:00:00+08:00');
const day = 86_400_000;
const first: SpendingHealthMonth = {
  month: '2024-02',
  from: edge - 29 * day,
  to: edge,
  incomeCents: 300,
  expenseCents: 400,
  refundIncomeCents: 0,
  activeDays: 2,
  limitCents: 600,
  debt: { openingCents: 100, closingCents: 200 },
};
const second = {
  ...first,
  month: '2024-03',
  from: edge,
  to: edge + 31 * day,
  incomeCents: 600,
  expenseCents: 300,
};
const last = (fields: Partial<SpendingHealthMonth> = {}, now = second.to) =>
  spendingHealth([first, { ...second, ...fields }], now)[1]!;

describe('spending health measures', () => {
  it('keeps negative surplus and compares the displayed hundredths of a percent', () => {
    const [feb, mar] = spendingHealth([first, second], second.to);
    expect(feb).toMatchObject({
      surplusBps: -3333,
      surplusChangeBps: null,
      budget: { usageBps: 6666 },
    });
    expect(mar).toMatchObject({ surplusBps: 5000, surplusChangeBps: 8333, budgetChangeBps: -1666 });
  });
  it('does not treat an unfinished month as a full comparison even in its final millisecond', () => {
    const open = last({}, second.to - 1);
    expect(open).toMatchObject({
      closed: false,
      surplusBps: null,
      budgetChangeBps: null,
      budget: { usageBps: 5000 },
    });
    expect(last().closed).toBe(true);
  });
  it('keeps single-day amounts and actual usage but withholds conclusions', () => {
    expect(last({ activeDays: 1 })).toMatchObject({
      surplusCents: 300,
      surplusBps: null,
      budget: { usageBps: 5000 },
      budgetChangeBps: null,
    });
    expect(last({ activeDays: 0, incomeCents: 0, expenseCents: 0 })).toMatchObject({
      budget: { usageBps: null },
      surplusBps: null,
    });
  });
  it('never bridges missing months or uses an unavailable denominator', () => {
    expect(last({ from: edge + day })).toMatchObject({
      surplusChangeBps: null,
      budgetChangeBps: null,
    });
    expect(last({ limitCents: null })).toMatchObject({
      surplusChangeBps: 8333,
      budget: null,
      budgetChangeBps: null,
    });
    expect(last({ limitCents: 0 })).toMatchObject({
      budget: { usageBps: null, remainingCents: -300 },
      budgetChangeBps: null,
    });
  });
  it('counts refunds in recorded income, withholds refund-only and zero-income surplus rates', () => {
    expect(last({ refundIncomeCents: 300 }).surplusBps).toBe(5000);
    for (const incomeCents of [0, 600]) {
      expect(last({ incomeCents, refundIncomeCents: incomeCents })).toMatchObject({
        surplusBps: null,
        surplusChangeBps: null,
        budgetChangeBps: -1666,
      });
    }
  });
  it('uses exact integer arithmetic, retaining amounts when a ratio is too large', () => {
    const max = Number.MAX_SAFE_INTEGER;
    const point = last({ incomeCents: max, expenseCents: max - 1, limitCents: max });
    expect(point).toMatchObject({
      surplusCents: 1,
      surplusBps: 0,
      budget: { usageBps: 9999, remainingCents: 1 },
    });
    expect(last({ incomeCents: 1, expenseCents: max, limitCents: 1 })).toMatchObject({
      surplusCents: 1 - max,
      surplusBps: null,
      budget: { usageBps: null, remainingCents: 1 - max },
      budgetChangeBps: null,
    });
  });
  it('measures liabilities independently of cash flow and distinguishes no scope from zero debt', () => {
    expect(last({ debt: null }).liabilities).toBeNull();
    const point = last(
      {
        debt: { openingCents: 100, closingCents: 0 },
        activeDays: 0,
        incomeCents: 0,
        expenseCents: 0,
      },
      edge,
    );
    expect(point.liabilities).toEqual({
      at: edge,
      openingCents: 100,
      closingCents: 0,
      changeCents: -100,
    });
  });
  it('rejects unsafe, contradictory or out-of-range inputs', () => {
    for (const fields of [
      { incomeCents: 1.1 },
      { refundIncomeCents: 601 },
      { activeDays: 32 },
      { activeDays: 0 },
      { limitCents: -1 },
      { debt: { openingCents: 0, closingCents: Number.MAX_SAFE_INTEGER + 1 } },
    ]) {
      expect(() => last(fields)).toThrow(RangeError);
    }
    expect(() => last({}, edge - 1)).toThrow(RangeError);
  });
});
