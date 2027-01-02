import { describe, expect, it } from 'vitest';
import {
  currencyAccountFlows,
  currencyBalanceSheet,
  type CurrencyPosting,
} from '../src/currency-ledger.js';
import { currencyMoney as money, type QuoteVersion } from '../src/currency.js';

const at = Date.parse('2026-01-31T23:59:59.999+08:00');
const price: QuoteVersion = {
  id: 'january',
  revision: 1,
  from: 'USD',
  to: 'CNY',
  day: '2026-01-31',
  value: '7.10',
  source: 'manual',
  billId: null,
};
const usd = (minor: number) => money('USD', minor);
const cny = (minor: number) => money('CNY', minor);
const accounts = [
  { id: 'a', opening: usd(15_000) },
  { id: 'b', opening: cny(-100) },
];
const transfer = {
  kind: 'transfer',
  fromAccountId: 'a',
  toAccountId: 'b',
  sent: usd(10_000),
  received: cny(71_000),
} as const;

describe('account currency and cash movements', () => {
  it('preserves gross transfer legs, charges the sending side once and treats refunds as income', () => {
    const [sender, receiver] = currencyAccountFlows(accounts, [
      { ...transfer, fee: { side: 'sender', cost: usd(100) } },
      { kind: 'income', accountId: 'a', amount: usd(1) },
      { kind: 'salary', accountId: 'a', amount: usd(2) },
      { kind: 'expense', accountId: 'a', amount: usd(3) },
      { kind: 'adjustment', accountId: 'a', amount: usd(-1) },
      { kind: 'loan', accountId: 'b', amount: cny(10) },
      { kind: 'investment', accountId: 'b', amount: cny(-12) },
    ]);
    expect(sender).toMatchObject({
      transferOut: usd(10_000),
      expense: usd(103),
      income: usd(1),
      salary: usd(2),
      adjustment: usd(-1),
      balance: usd(4_899),
    });
    expect(receiver).toMatchObject({
      transferIn: cny(71_000),
      expense: cny(0),
      income: cny(0),
      balance: cny(70_898),
    });
  });

  it('counts only explicit receiving fees and never manufactures an expense from a spread', () => {
    const [a, b] = currencyAccountFlows(accounts, [
      { ...transfer, fee: { side: 'receiver', cost: cny(200) } },
    ]);
    expect(a).toMatchObject({ expense: usd(0), balance: usd(5_000) });
    expect(b).toMatchObject({ transferIn: cny(71_000), expense: cny(200), balance: cny(70_700) });
    const spread = currencyAccountFlows(accounts, [{ ...transfer, received: cny(70_800) }]);
    expect(spread[1]).toMatchObject({
      transferIn: cny(70_800),
      expense: cny(0),
      balance: cny(70_700),
    });
  });

  it('rejects mismatched legs, invalid postings and missing or duplicate accounts', () => {
    const invalid: CurrencyPosting[] = [
      { ...transfer, fromAccountId: 'b', sent: cny(71_000) },
      { ...transfer, received: usd(10_000) },
      { ...transfer, fee: { side: 'receiver', cost: usd(1) } },
      { ...transfer, fee: { side: 'receiver', cost: cny(71_000) } },
      { kind: 'expense', accountId: 'a', amount: cny(100) },
      { kind: 'income', accountId: 'missing', amount: usd(1) },
      { kind: 'income', accountId: 'a', amount: usd(0) },
      { kind: 'salary', accountId: 'b', amount: cny(-1) },
      { kind: 'investment', accountId: 'a', amount: usd(1) },
      { kind: 'loan', accountId: 'a', amount: usd(1) },
    ];
    for (const posting of invalid)
      expect(() => currencyAccountFlows(accounts, [posting])).toThrow(RangeError);
    expect(() => currencyAccountFlows([...accounts, ...accounts], [])).toThrow('account');
  });

  it('uses exact intermediate sums and rejects unsafe totals even when they cancel', () => {
    const max = Number.MAX_SAFE_INTEGER;
    const entry = { kind: 'income', accountId: 'a', amount: usd(max) } as const;
    const offset = { kind: 'expense', accountId: 'a', amount: usd(max) } as const;
    expect(currencyAccountFlows(accounts, [entry, offset])[0]?.balance).toEqual(usd(15_000));
    expect(() => currencyAccountFlows(accounts, [entry])).toThrow('unsafe');
    expect(() => currencyAccountFlows(accounts, [entry, entry, offset, offset])).toThrow('unsafe');
  });
});

describe('point-in-time valuation of original balances', () => {
  const balances = [
    { accountId: 'a', balance: usd(1) },
    { accountId: 'b', balance: usd(-1) },
    { accountId: 'c', balance: cny(50) },
    { accountId: 'd', balance: money('KWD', 0) },
  ];
  it('keeps both sides unavailable across Beijing midnight and never reuses a bill quote', () => {
    const bill = { ...price, id: 'statement', source: 'statement', billId: 'one' } as const;
    for (const [instant, quotes, day] of [
      [at, [bill], '2026-01-31'],
      [at + 1, [price], '2026-02-01'],
    ] as const) {
      const sheet = currencyBalanceSheet(balances, instant, quotes);
      expect(sheet).toMatchObject({
        assets: null,
        liabilities: null,
        net: null,
        missing: { ['USD/CNY/' + day]: 2 },
      });
      expect(sheet.originals).toEqual([
        { assets: usd(1), liabilities: usd(1), net: usd(0) },
        { assets: cny(50), liabilities: cny(0), net: cny(50) },
        { assets: money('KWD', 0), liabilities: money('KWD', 0), net: money('KWD', 0) },
      ]);
      expect(sheet.items.map((item) => item.value)).toEqual([null, null, cny(50), cny(0)]);
    }
    expect(currencyBalanceSheet(balances.slice(1), at, [])).toMatchObject({
      assets: cny(50),
      liabilities: null,
      net: null,
    });
  });

  it('uses the latest revision for the exact day, exposes the reference and rejects ambiguity', () => {
    const correction = { ...price, revision: 2, value: '7.50' };
    const sheet = currencyBalanceSheet(balances, at, [correction, price]);
    expect(sheet).toMatchObject({
      assets: cny(58),
      liabilities: cny(8),
      net: cny(50),
      missing: {},
    });
    expect(sheet.items[0]?.ref).toEqual({ id: price.id, revision: 2 });
    expect(sheet.items[2]?.ref).toBeNull();
    expect(() =>
      currencyBalanceSheet(balances, at, [price, { ...correction, id: 'another' }]),
    ).toThrow('ambiguous');
    expect(() => currencyBalanceSheet(balances, at, [price, price])).toThrow('reference');
    expect(() => currencyBalanceSheet([...balances, ...balances], at, [])).toThrow('account');
  });

  it('rounds per account and bounds all reported sums', () => {
    const rows = ['a', 'b'].map((accountId) => ({ accountId, balance: money('JPY', 1) }));
    const yen = { ...price, from: 'JPY', value: '0.045' } as const;
    expect(currencyBalanceSheet(rows, at, [yen]).net).toEqual(cny(10));
    expect(
      currencyBalanceSheet([{ accountId: 'a', balance: money('JPY', 2) }], at, [yen]).net,
    ).toEqual(cny(9));
    expect(currencyBalanceSheet([], at, []).net).toEqual(cny(0));
    expect(() =>
      currencyBalanceSheet(
        rows.map(({ accountId }) => ({
          accountId,
          balance: cny(Number.MAX_SAFE_INTEGER),
        })),
        at,
        [],
      ),
    ).toThrow('unsafe');
  });
});
