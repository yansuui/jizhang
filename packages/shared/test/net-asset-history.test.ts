import { describe, expect, it } from 'vitest';
import { computeAccountBalances, computeBalanceSheet } from '../src/account-balance.js';
import { computeNetAssetHistory, type NetAssetHistoryInput } from '../src/net-asset-history.js';

function fixture(): NetAssetHistoryInput {
  return {
    accounts: [{ id: 'cash', initialBalanceCents: 10_000 }, { id: 'card', initialBalanceCents: -3000 }],
    transactions: [
      { id: 'expense', accountId: 'cash', type: 0, categoryId: 'food', amountCents: 1000, date: 10, isRefund: false },
      { id: 'refund', accountId: 'cash', type: 1, categoryId: 'refund', amountCents: 300, date: 20, isRefund: true },
    ],
    salaries: [{ accountId: 'cash', amountCents: 5000, date: 20 }],
    transfers: [{ fromAccountId: 'cash', toAccountId: 'card', amountCents: 2000, date: 30 }],
    adjustments: [{ accountId: 'cash', amountCents: 200, date: 40, reversedAt: 50 }],
  };
}

describe('net asset history accounting', () => {
  it('splits positive balances and liabilities by sign, not account type', () => {
    expect(computeNetAssetHistory(fixture(), [0])[0]).toMatchObject({ assetsCents: 10_000, liabilitiesCents: 3000, netCents: 7000 });
  });
  it('includes facts exactly at their timestamp and counts salary and refund once', () => {
    expect(computeNetAssetHistory(fixture(), [9, 10, 19, 20]).map((point) => point.netCents)).toEqual([7000, 6000, 6000, 11_300]);
  });
  it('leaves internal transfer net unchanged and shows each account contribution', () => {
    const [before, after] = computeNetAssetHistory(fixture(), [29, 30]);
    expect(before?.netCents).toBe(after?.netCents);
    expect(after).toMatchObject({ assetsCents: 12_300, liabilitiesCents: 1000, items: [{ accountId: 'cash', balanceCents: 12_300 }, { accountId: 'card', balanceCents: -1000 }] });
  });
  it('keeps the selected side of a transfer to an account outside the scope', () => {
    const input = fixture();
    const [before, after] = computeNetAssetHistory({ ...input, accounts: input.accounts.slice(0, 1) }, [29, 30]);
    expect(after!.netCents - before!.netCents).toBe(-2000);
  });
  it('does not create a negative correction when a future-effective adjustment was already cancelled', () => {
    const input = { ...fixture(), adjustments: [{ accountId: 'cash', amountCents: 200, date: 50, reversedAt: 40 }] };
    expect(computeNetAssetHistory(input, [39, 40, 49, 50]).map((point) => point.netCents)).toEqual([11_300, 11_300, 11_300, 11_300]);
  });
  it('retains the adjustment before reversal and cancels it at reversal', () => {
    expect(computeNetAssetHistory(fixture(), [39, 40, 49, 50]).map((point) => point.netCents)).toEqual([11_300, 11_500, 11_500, 11_300]);
  });
  it('agrees with existing current balances after all booked entries and reversals', () => {
    const input = fixture();
    const current = computeBalanceSheet(computeAccountBalances({ ...input, adjustments: [] }));
    expect(computeNetAssetHistory(input, [100])[0]).toMatchObject(current);
  });
  it('supports negative net worth, overpaid cards and empty scopes', () => {
    const input = fixture();
    expect(computeNetAssetHistory({ ...input, accounts: [{ id: 'cash', initialBalanceCents: -5000 }] }, [0])[0]).toMatchObject({ assetsCents: 0, liabilitiesCents: 5000, netCents: -5000 });
    expect(computeNetAssetHistory({ ...input, accounts: [{ id: 'card', initialBalanceCents: 100 }] }, [30])[0]).toMatchObject({ assetsCents: 2100, liabilitiesCents: 0, netCents: 2100 });
    expect(computeNetAssetHistory({ ...input, accounts: [] }, [50])[0]).toMatchObject({ assetsCents: 0, liabilitiesCents: 0, netCents: 0, items: [] });
  });
  it('rejects unsafe source amounts, aggregate overflow and unordered instants', () => {
    const input = fixture();
    expect(() => computeNetAssetHistory({ ...input, accounts: [{ id: 'cash', initialBalanceCents: 0.5 }] }, [0])).toThrow(RangeError);
    expect(() => computeNetAssetHistory({ ...input, accounts: [{ id: 'cash', initialBalanceCents: Number.MAX_SAFE_INTEGER }] }, [20])).toThrow(RangeError);
    expect(() => computeNetAssetHistory({ ...input, accounts: [{ id: 'a', initialBalanceCents: Number.MAX_SAFE_INTEGER }, { id: 'b', initialBalanceCents: 1 }] }, [0])).toThrow(RangeError);
    expect(() => computeNetAssetHistory(input, [20, 10])).toThrow(RangeError);
  });
  it('does not round same-instant cancellation near the safe integer boundary', () => {
    const input = fixture();
    const result = computeNetAssetHistory({ ...input, accounts: [{ id: 'cash', initialBalanceCents: Number.MAX_SAFE_INTEGER }], salaries: [], transfers: [], adjustments: [], transactions: [
      { ...input.transactions[0]!, type: 1, amountCents: 10, date: 1 },
      { ...input.transactions[0]!, type: 0, amountCents: 10, date: 1 },
    ] }, [1]);
    expect(result[0]?.netCents).toBe(Number.MAX_SAFE_INTEGER);
  });
});
