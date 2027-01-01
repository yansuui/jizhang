import { describe, expect, it } from 'vitest';
import { calculateItemCost, type ItemCostInput } from '../src/item-cost.js';

const input: ItemCostInput = {
  heldDays: 0,
  purchasePriceCents: 10_000,
  refundCents: 2_000,
  repairCents: 500,
  recoveryCents: 0,
  method: 'straightLine',
  usefulLifeDays: 100,
  residualCents: 1_000,
};

describe('item costs', () => {
  it('starts at the refunded purchase basis and leaves same-day cost undefined', () => {
    expect(calculateItemCost(input)).toEqual({
      netCostCents: 8_500,
      dailyCostCents: null,
      estimatedValueCents: 8_000,
      depreciatedCents: 0,
    });
  });

  it('uses cumulative straight-line depreciation, never including repair or sale in valuation', () => {
    expect(calculateItemCost({ ...input, heldDays: 33, recoveryCents: 7_000 })).toEqual({
      netCostCents: 1_500,
      dailyCostCents: 45,
      estimatedValueCents: 5_690,
      depreciatedCents: 2_310,
    });
    for (const heldDays of [100, 101, 200_000]) {
      expect(calculateItemCost({ ...input, heldDays })).toMatchObject({
        estimatedValueCents: 1_000,
        depreciatedCents: 7_000,
      });
    }
  });

  it('never raises an estimate when a later refund reduces the basis below the residual', () => {
    expect(calculateItemCost({ ...input, heldDays: 101, refundCents: 9_800 })).toMatchObject({
      estimatedValueCents: 200,
      depreciatedCents: 0,
      netCostCents: 700,
    });
  });

  it('keeps the old daily cost and rounding rule when no depreciation is selected', () => {
    const noDepreciation = { ...input, method: 'none' as const, usefulLifeDays: null, heldDays: 2 };
    expect(calculateItemCost({ ...noDepreciation, recoveryCents: 8_503 })).toEqual({
      netCostCents: -3,
      dailyCostCents: -1,
      estimatedValueCents: 8_000,
      depreciatedCents: 0,
    });
    expect(calculateItemCost({ ...noDepreciation, recoveryCents: 8_497 }).dailyCostCents).toBe(2);
  });

  it('distinguishes an unknown purchase, unclear refund and unknown sale from zero', () => {
    for (const missing of [{ purchasePriceCents: null }, { refundCents: null }]) {
      expect(calculateItemCost({ ...input, heldDays: 20, ...missing })).toEqual({
        estimatedValueCents: null,
        depreciatedCents: null,
        netCostCents: null,
        dailyCostCents: null,
      });
    }
    expect(calculateItemCost({ ...input, heldDays: 1, recoveryCents: null })).toEqual({
      estimatedValueCents: 7_930,
      depreciatedCents: 70,
      netCostCents: null,
      dailyCostCents: null,
    });
    expect(calculateItemCost({ ...input, heldDays: 1, refundCents: 10_000 })).toMatchObject({
      netCostCents: 500,
      estimatedValueCents: 0,
    });
  });

  it('uses exact integer math near the limit of safe cents', () => {
    const high = {
      ...input,
      purchasePriceCents: Number.MAX_SAFE_INTEGER,
      refundCents: 0,
      repairCents: 0,
      residualCents: 0,
      heldDays: 2,
      usefulLifeDays: 3,
    };
    expect(calculateItemCost(high)).toMatchObject({
      depreciatedCents: 6_004_799_503_160_661,
      estimatedValueCents: 3_002_399_751_580_330,
      dailyCostCents: 4_503_599_627_370_496,
    });
    expect(() => calculateItemCost({ ...high, repairCents: 1 })).toThrow(RangeError);
  });

  it('rejects malformed or negative inputs and out-of-range useful lifetimes', () => {
    for (const invalid of [
      { heldDays: -1 },
      { repairCents: 0.5 },
      { residualCents: -1 },
      { recoveryCents: -1 },
      { purchasePriceCents: Number.NaN },
      { refundCents: 10_001 },
      { usefulLifeDays: 0 },
      { usefulLifeDays: 36_501 },
      { usefulLifeDays: null },
      { method: 'none' as const },
    ]) {
      expect(() => calculateItemCost({ ...input, ...invalid })).toThrow(RangeError);
    }
  });
});
