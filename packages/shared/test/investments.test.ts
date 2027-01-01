import { describe, expect, it } from 'vitest';
import {
  computeInvestments,
  investmentChanges,
  investmentTotals,
  type InvestmentEvent,
} from '../src/index.js';

const unit = 1_000_000;
const buy: InvestmentEvent = {
  revision: 1,
  accountId: 'cash',
  name: '示例',
  kind: 'buy',
  date: 1,
  quantityMicros: 10 * unit,
  amountCents: 10000,
  feeCents: 100,
  priceCents: 0,
};
const sell: InvestmentEvent = {
  ...buy,
  revision: 2,
  kind: 'sell',
  date: 2,
  quantityMicros: 4 * unit,
  amountCents: 4800,
  feeCents: 50,
};
const dividend: InvestmentEvent = {
  ...buy,
  revision: 3,
  kind: 'dividend',
  date: 3,
  quantityMicros: 0,
  amountCents: 200,
  feeCents: 0,
};
const quote: InvestmentEvent = {
  ...dividend,
  revision: 4,
  kind: 'quote',
  date: 4,
  amountCents: 0,
  priceCents: 1300,
};
const close: InvestmentEvent = {
  ...sell,
  revision: 5,
  date: 5,
  quantityMicros: 6 * unit,
  amountCents: 5400,
};

describe('investment events', () => {
  it('distinguishes an absent quote, zero price and empty portfolio', () => {
    expect(investmentTotals([])).toMatchObject({
      marketValueCents: 0,
      totalGainCents: 0,
      missingPriceCount: 0,
    });
    expect(investmentTotals(computeInvestments([buy]))).toMatchObject({
      valueCents: 10100,
      marketValueCents: null,
      totalGainCents: null,
      unrealizedCents: null,
      missingPriceCount: 1,
    });
    expect(computeInvestments([buy, { ...quote, priceCents: 0 }])[0]).toMatchObject({
      valueCents: 0,
      marketValueCents: 0,
      unrealizedCents: -10100,
      priceAt: 4,
    });
  });
  it('deducts each fee once and separates realized proceeds, dividend and unrealized appreciation', () => {
    const items = computeInvestments([sell, buy, quote, dividend]);
    expect(investmentTotals(items)).toEqual({
      feeCents: 150,
      costCents: 6060,
      dividendCents: 200,
      realizedCents: 910,
      unrealizedCents: 1740,
      totalGainCents: 2650,
      marketValueCents: 7800,
      valueCents: 7800,
      missingPriceCount: 0,
    });
    expect(items[0]!.entries[1]).toMatchObject({
      cashCents: 4750,
      soldCostCents: 4040,
      realizedCents: 710,
    });
    expect(investmentChanges(items).reduce((sum, row) => sum + row.amountCents, 0)).toBe(2650);
  });
  it('carries an effective quote through partial sales, then clears it on full liquidation', () => {
    const items = computeInvestments([buy, sell, { ...quote, date: 1 }, close]);
    expect(items[0]!.entries.map((e) => e.valueCents)).toEqual([10100, 13000, 7800, 0]);
    expect(items[0]).toMatchObject({
      costCents: 0,
      quantityMicros: 0,
      priceCents: null,
      unrealizedCents: 0,
      totalGainCents: 0,
    });
    expect(
      computeInvestments([buy, sell, quote, close, { ...buy, revision: 6, date: 6 }])[0]!
        .marketValueCents,
    ).toBeNull();
  });
  it('recomputes moving average after backfill, independent of input order, ties use revision', () => {
    const extra = { ...buy, revision: 3, quantityMicros: 2 * unit, amountCents: 1900, feeCents: 0 };
    const item = computeInvestments([extra, sell, buy])[0]!;
    expect(item.entries.map((e) => e.revision)).toEqual([1, 3, 2]);
    expect(item).toMatchObject({ costCents: 8000, quantityMicros: 8 * unit, realizedCents: 750 });
    expect(computeInvestments([sell, { ...extra, date: 2 }, buy])[0]!.realizedCents).toBe(710);
  });
  it('allocates cents half up and sells the exact remainder for fractional units', () => {
    const opening = { ...buy, quantityMicros: 2, amountCents: 3, feeCents: 0 };
    const first = { ...sell, quantityMicros: 1, amountCents: 1, feeCents: 0 };
    const item = computeInvestments([opening, first, { ...first, revision: 3 }])[0]!;
    expect(item.entries.map((e) => e.soldCostCents)).toEqual([0, 2, 1]);
    expect(item).toMatchObject({ costCents: 0, realizedCents: -1 });
    expect(
      computeInvestments([opening, { ...quote, priceCents: 250000 }])[0]!.marketValueCents,
    ).toBe(1);
  });
  it('keeps like names in separate cash accounts and discloses partial pricing', () => {
    const other = { ...buy, accountId: 'other', revision: 5 };
    const items = computeInvestments([buy, quote, other]);
    expect(items).toHaveLength(2);
    expect(investmentTotals(items)).toMatchObject({
      missingPriceCount: 1,
      valueCents: 23100,
      unrealizedCents: null,
      totalGainCents: null,
    });
    expect(() => computeInvestments([buy, { ...sell, accountId: 'other' }])).toThrow();
  });
  it('uses exact products beyond floating point and rejects unsafe results', () => {
    const large = {
      ...buy,
      quantityMicros: Number.MAX_SAFE_INTEGER,
      amountCents: Number.MAX_SAFE_INTEGER,
      feeCents: 0,
    };
    const sold = { ...sell, quantityMicros: Number.MAX_SAFE_INTEGER - 1 };
    expect(computeInvestments([large, sold])[0]!.costCents).toBe(1);
    expect(() => computeInvestments([large, { ...quote, priceCents: unit + 1 }])).toThrow();
    expect(() => computeInvestments([{ ...large, feeCents: 1 }])).toThrow();
    expect(() =>
      investmentTotals(computeInvestments([large, { ...buy, name: '其他', revision: 2 }])),
    ).toThrow();
  });
  it('rejects impossible histories and inconsistent fields', () => {
    for (const events of [
      [buy, buy],
      [sell],
      [dividend],
      [quote],
      [buy, sell, close, { ...quote, date: 6 }],
      [buy, { ...sell, feeCents: 4801 }],
      [{ ...buy, amountCents: 1.5 }],
      [buy, { ...quote, quantityMicros: 1 }],
      [buy, { ...dividend, feeCents: 1 }],
      [buy, sell, close, { ...sell, date: 1, revision: 6 }],
    ]) {
      expect(() => computeInvestments(events)).toThrow();
    }
  });
});
