import { describe, it, expect } from 'vitest';
import {
  currencyMoney,
  parseCurrencyAmount,
  formatCurrencyAmount,
  currencyReport,
  convertToCny,
  type Currency,
  type QuoteVersion,
  currencyTransfer,
  sumCurrency,
} from '../src/currency.js';

const at = Date.parse('2026-02-28T23:59:59.999+08:00');
const rate: QuoteVersion = {
  id: 'daily',
  revision: 1,
  from: 'USD',
  to: 'CNY',
  day: '2026-02-28',
  value: '7.10',
  source: 'manual',
  billId: null,
};

describe('currency amounts and historical versions', () => {
  it.each(['JPY', 'CNY', 'USD', 'KWD'] as Currency[])(
    'round-trips signed %s without floating conversion',
    (currency) => {
      for (const minor of [
        -Number.MAX_SAFE_INTEGER,
        -1001,
        -1,
        0,
        1,
        1001,
        Number.MAX_SAFE_INTEGER,
      ]) {
        const original = currencyMoney(currency, minor);
        expect(parseCurrencyAmount(currency, formatCurrencyAmount(original))).toEqual(original);
      }
      expect(parseCurrencyAmount(currency, '-000')).toEqual({ currency, minor: 0 });
      for (const value of ['', '+1', ' 1', '1.', '1e3', '1,00', '1\n', '1.0000', '--1', '-']) {
        expect(() => parseCurrencyAmount(currency, value)).toThrow(RangeError);
      }
    },
  );
  it('validates runtime inputs and intermediate precision', () => {
    expect(() => currencyMoney('constructor' as Currency, 1)).toThrow('unsupported');
    expect(() => parseCurrencyAmount('CNY', 1 as unknown as string)).toThrow('decimal');
    expect(() => sumCurrency('USD', [{ currency: 'USD', minor: 1.5 }])).toThrow();
    const max = currencyMoney('USD', Number.MAX_SAFE_INTEGER);
    expect(convertToCny(max, at, { ...rate, value: '0.000000000001' })?.minor).toBe(9007);
    expect(
      convertToCny(currencyMoney('KWD', -1), at, { ...rate, from: 'KWD', value: '5' })?.minor,
    ).toBe(-1);
    expect(() => currencyTransfer(max, max, { side: 'third' as 'sender', cost: max })).toThrow(
      'fee',
    );
    expect(() => convertToCny(max, at, { ...rate, source: 'other' as 'manual' })).toThrow();
  });
  it('rejects duplicate revisions, invalid binding and implicit repricing', () => {
    const item = {
      id: 'one',
      at,
      amount: currencyMoney('USD', 100),
      ref: { id: 'daily', revision: 1 },
    };
    expect(() => currencyReport([item], [rate, { ...rate, value: '7.15' }])).toThrow('reference');
    expect(() =>
      currencyReport([item], [rate, { ...rate, revision: 2, day: '2026-03-01' }]),
    ).toThrow('reference');
    expect(() => currencyReport([item], [rate, { ...rate, revision: 2, from: 'JPY' }])).toThrow(
      'reference',
    );
    expect(() => currencyReport([item], [{ ...rate, billId: 'one' }])).toThrow('reference');
    expect(() => currencyReport([item], [{ ...rate, revision: 0 }])).toThrow('reference');
    expect(currencyReport([{ ...item, ref: null }], [rate]).total).toBeNull();
    expect(currencyReport([], [])).toEqual({
      total: currencyMoney('CNY', 0),
      originals: [],
      missing: {},
    });
  });
});
