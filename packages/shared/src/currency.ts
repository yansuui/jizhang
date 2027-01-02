/** Original currency quantities. Only a final, checked integer crosses the JSON boundary. */
import { ledgerDayTime } from './stats-window.js';

export const CURRENCY_SCALE = Object.freeze({ CNY: 2, USD: 2, JPY: 0, KWD: 3 } as const);
export type Currency = keyof typeof CURRENCY_SCALE;
export type Money = Readonly<{ currency: Currency; minor: number }>;
export type ExchangeQuote = Readonly<{
  from: Currency;
  to: Currency;
  day: string;
  value: string;
  source: 'manual' | 'statement';
}>;
export type QuoteRef = Readonly<{ id: string; revision: number }>;
export type QuoteVersion = ExchangeQuote & QuoteRef & { readonly billId: string | null };
export type CurrencyBill = Readonly<{
  id: string;
  at: number;
  amount: Money;
  ref: QuoteRef | null;
}>;

export function isCurrency(code: unknown): code is Currency {
  return typeof code === 'string' && Object.hasOwn(CURRENCY_SCALE, code);
}

export function currencyMoney(currency: Currency, minor: number | bigint): Money {
  if (!isCurrency(currency)) throw new RangeError('unsupported currency');
  if (
    (typeof minor !== 'bigint' && !Number.isSafeInteger(minor)) ||
    !Number.isSafeInteger(Number(minor))
  )
    throw new RangeError('unsafe minor units');
  return { currency, minor: Number(minor) || 0 };
}

export function decimalUnits(text: unknown, places: number): bigint {
  if (typeof text !== 'string' || !Number.isInteger(places) || places < 0 || places > 12)
    throw new RangeError('expected decimal text');
  const match = /^(\d+)(?:\.(\d+))?$/.exec(text);
  const fraction = match?.[2] ?? '';
  if (!match || fraction.length > places) throw new RangeError('invalid precision');
  const whole = match[1]!.replace(/^0+/, '');
  if (whole.length > 16) throw new RangeError('unsafe decimal units');
  return BigInt((whole || '0') + fraction.padEnd(places, '0'));
}

export function parseCurrencyAmount(currency: string, text: string): Money {
  if (!isCurrency(currency)) throw new RangeError('unsupported currency');
  if (typeof text !== 'string') throw new RangeError('expected decimal text');
  const negative = text.startsWith('-');
  const unsigned = decimalUnits(negative ? text.slice(1) : text, CURRENCY_SCALE[currency]);
  return currencyMoney(currency, negative ? -unsigned : unsigned);
}

export function formatCurrencyAmount(row: Money): string {
  const { currency, minor } = currencyMoney(row.currency, row.minor);
  const places = CURRENCY_SCALE[currency];
  const units = String(Math.abs(minor)).padStart(places + 1, '0');
  return (
    (minor < 0 ? '-' : '') + (places ? units.slice(0, -places) + '.' + units.slice(-places) : units)
  );
}

export function sumCurrency(currency: Currency, rows: readonly Money[]): Money {
  let total = 0n;
  for (const row of rows) {
    if (row.currency !== currency) throw new RangeError('mixed currencies');
    total += BigInt(currencyMoney(row.currency, row.minor).minor);
  }
  return currencyMoney(currency, total);
}

export function exchangeDay(at: number): string {
  const day = new Date(ledgerDayTime(at).day * 86_400_000).toISOString();
  if (!/^\d{4}-/.test(day)) throw new RangeError('invalid quote day');
  return day.slice(0, 10);
}

export function isExchangeDay(day: unknown): day is string {
  if (typeof day !== 'string' || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return false;
  const time = Date.parse(day + 'T00:00:00Z');
  return Number.isFinite(time) && new Date(time).toISOString().slice(0, 10) === day;
}

/** Validate the whole quote before deciding whether its date applies. */
export function exchangeRateUnits(quote: ExchangeQuote): bigint {
  if (!isExchangeDay(quote.day)) throw new RangeError('invalid quote day');
  if (!isCurrency(quote.from) || quote.from === 'CNY' || quote.to !== 'CNY')
    throw new RangeError('wrong pair');
  if (quote.source !== 'manual' && quote.source !== 'statement')
    throw new RangeError('invalid quote source');
  const rate = decimalUnits(quote.value, 12);
  if (!rate) throw new RangeError('zero rate');
  return rate;
}

export function convertToCny(row: Money, at: number, quote?: ExchangeQuote): Money | null {
  const { currency, minor } = currencyMoney(row.currency, row.minor);
  const day = exchangeDay(at);
  if (!quote) return currency === 'CNY' || !minor ? currencyMoney('CNY', minor) : null;
  const rate = exchangeRateUnits(quote);
  if (quote.from !== currency) throw new RangeError('wrong pair');
  if (!minor) return currencyMoney('CNY', 0);
  if (quote.day !== day) return null;
  const numerator = BigInt(Math.abs(minor)) * rate * 100n;
  const denominator = 10n ** BigInt(12 + CURRENCY_SCALE[currency]);
  const rounded = (numerator + denominator / 2n) / denominator;
  return currencyMoney('CNY', minor < 0 ? -rounded : rounded);
}

export function consolidatedCny(rows: readonly (Money | null)[]): Money | null {
  const priced = rows.filter((row): row is Money => row !== null);
  return priced.length === rows.length ? sumCurrency('CNY', priced) : null;
}

function quoteIndex(versions: readonly QuoteVersion[]) {
  const index = new Map<string, QuoteVersion>();
  const series = new Map<string, QuoteVersion>();
  for (const quote of versions) {
    exchangeRateUnits(quote);
    const existing = series.get(quote.id);
    const key = quote.id + '/' + quote.revision;
    if (
      typeof quote.id !== 'string' ||
      !quote.id ||
      (existing &&
        (existing.from !== quote.from ||
          existing.day !== quote.day ||
          existing.billId !== quote.billId)) ||
      !Number.isSafeInteger(quote.revision) ||
      quote.revision < 1 ||
      index.has(key) ||
      (quote.billId !== null &&
        (typeof quote.billId !== 'string' || !quote.billId || quote.source !== 'statement'))
    )
      throw new RangeError('invalid quote reference');
    index.set(key, quote);
    series.set(quote.id, quote);
  }
  return index;
}

/** Only a ledger-wide quote for this exact Beijing day can value an account. */
export function dailyExchangeRates(at: number, versions: readonly QuoteVersion[]) {
  const day = exchangeDay(at);
  const rates = new Map<Currency, QuoteVersion>();
  for (const rate of quoteIndex(versions).values()) {
    if (rate.day !== day || rate.billId !== null) continue;
    const current = rates.get(rate.from);
    if (current && current.id !== rate.id) throw new RangeError('ambiguous daily rate');
    if (!current || current.revision < rate.revision) rates.set(rate.from, rate);
  }
  return rates;
}

/** A null reference stays unpriced even if a daily rate is added later. */
export function currencyReport(bills: readonly CurrencyBill[], versions: readonly QuoteVersion[]) {
  const index = quoteIndex(versions);
  const missing = new Map<string, number>();
  const groups = new Map<Currency, bigint>();
  const values = bills.map(({ id, amount, at, ref }) => {
    const day = exchangeDay(at);
    const quote = ref ? index.get(ref.id + '/' + ref.revision) : undefined;
    if (
      ref &&
      (!quote ||
        !Number.isSafeInteger(ref.revision) ||
        quote.day !== day ||
        quote.from !== amount.currency ||
        (quote.billId !== null && quote.billId !== id))
    )
      throw new RangeError('invalid quote reference');
    const value = convertToCny(amount, at, quote);
    groups.set(amount.currency, (groups.get(amount.currency) ?? 0n) + BigInt(amount.minor));
    if (!value) {
      const key = [amount.currency, 'CNY', day].join('/');
      missing.set(key, (missing.get(key) ?? 0) + 1);
    }
    return value;
  });
  return {
    total: consolidatedCny(values),
    originals: Array.from(groups, ([currency, total]) => currencyMoney(currency, total)),
    missing: Object.fromEntries(missing),
  };
}

/** Principal legs are gross. Only an explicit fee contributes an expense. */
export function currencyTransfer(
  sent: Money,
  received: Money,
  fee?: { side: 'sender' | 'receiver'; cost: Money },
) {
  if (sent.minor <= 0 || received.minor <= 0) throw new RangeError('invalid principal');
  if (sent.currency === received.currency && sent.minor !== received.minor)
    throw new RangeError('unequal principal');
  if (fee && (fee.cost.minor <= 0 || (fee.side !== 'sender' && fee.side !== 'receiver')))
    throw new RangeError('invalid fee');
  const charge = (side: 'sender' | 'receiver') =>
    fee?.side === side ? [currencyMoney(fee.cost.currency, -fee.cost.minor)] : [];
  const credit = sumCurrency(received.currency, [received, ...charge('receiver')]);
  if (credit.minor <= 0) throw new RangeError('no net credit');
  return {
    debit: sumCurrency(sent.currency, [
      currencyMoney(sent.currency, -sent.minor),
      ...charge('sender'),
    ]),
    credit,
    expenses: fee ? [fee.cost] : [],
  };
}
