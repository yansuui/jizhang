// Executable examples for docs/multi-currency.md only. No exported or persisted money model.
import { describe, expect, it } from 'vitest';
import { computeAccountBalances, computeBalanceSheet } from '../src/account-balance.js';
import { formatCents } from '../src/budget-engine.js';
import { parseCsvAmountCents } from '../src/csv.js';
import { allocateFundIncomeCents } from '../src/fund-budget.js';
import { loanMovement, loanPositions } from '../src/loans.js';
import { computeNetAssetHistory } from '../src/net-asset-history.js';
import { TYPE_EXPENSE, TYPE_INCOME } from '../src/types.js';

const scale = { CNY: 2, USD: 2, JPY: 0, KWD: 3 } as const;
type Currency = keyof typeof scale;
type Money = Readonly<{ currency: Currency; minor: number }>;
type Quote = Readonly<{
  from: Currency;
  to: Currency;
  day: string;
  source: 'manual' | 'statement';
  value: string;
}>;

const first = Date.parse('2026-01-31T23:59:59.999+08:00');
const next = first + 1;
const beijing = new Intl.DateTimeFormat('sv-SE', { timeZone: 'Asia/Shanghai' });
const jan: Quote = { from: 'USD', to: 'CNY', day: '2026-01-31', source: 'manual', value: '7.10' };
const feb: Quote = { ...jan, day: '2026-02-01', value: '7.30' };

function money(currency: Currency, minor: bigint | number): Money {
  if (!Number.isSafeInteger(Number(minor))) throw new RangeError('unsafe minor units');
  return { currency, minor: Number(minor) };
}

// Parse unsigned decimal text without ever converting the fractional part to a JS number.
function digits(text: unknown, places: number): bigint {
  if (typeof text !== 'string') throw new RangeError('expected decimal text');
  const match = /^(\d+)(?:\.(\d+))?$/.exec(text);
  const fraction = match?.[2] ?? '';
  if (!match || fraction.length > places) throw new RangeError('invalid precision');
  return BigInt(match[1] + fraction.padEnd(places, '0'));
}

function original(code: string, text: string): Money {
  if (!Object.hasOwn(scale, code)) throw new RangeError('unsupported currency');
  const currency = code as Currency;
  return money(currency, digits(text, scale[currency]));
}

function sum(currency: Currency, rows: readonly Money[]): Money {
  let total = 0n;
  for (const row of rows) {
    if (row.currency !== currency) throw new RangeError('mixed currencies');
    total += BigInt(row.minor);
  }
  return money(currency, total);
}

function base(row: Money, at: number, quote?: Quote): Money | null {
  if (row.currency === 'CNY' || row.minor === 0) return money('CNY', row.minor);
  if (!quote) return null;
  const midnight = Date.parse(quote.day + 'T00:00:00Z');
  if (
    !/^\d{4}-\d{2}-\d{2}$/.test(quote.day) ||
    !Number.isFinite(midnight) ||
    new Date(midnight).toISOString().slice(0, 10) !== quote.day
  ) {
    throw new RangeError('invalid quote day');
  }
  if (quote.from !== row.currency || quote.to !== 'CNY') throw new RangeError('wrong pair');
  const rate = digits(quote.value, 12);
  if (rate === 0n) throw new RangeError('zero rate');
  if (quote.day !== beijing.format(at)) return null;
  const numerator = BigInt(Math.abs(row.minor)) * rate * 10n ** BigInt(scale.CNY);
  const denominator = 10n ** BigInt(12 + scale[row.currency]);
  const rounded =
    numerator / denominator + (2n * (numerator % denominator) >= denominator ? 1n : 0n);
  return money('CNY', row.minor < 0 ? -rounded : rounded);
}

function consolidated(rows: readonly (Money | null)[]): Money | null {
  const priced = rows.filter((row): row is Money => row !== null);
  return priced.length === rows.length ? sum('CNY', priced) : null;
}

// A locked quote and an unpriced bill must both survive a change to the current daily rate.
type QuoteRef = Readonly<{ id: string; revision: number }>;
type Version = Quote & QuoteRef & { billId: string | null };
type Bill = Readonly<{ id: string; amount: Money; at: number; ref: QuoteRef | null }>;

function report(bills: readonly Bill[], versions: readonly Version[]) {
  const missing = new Map<string, number>();
  const groups = new Map<Currency, Money[]>();
  const values = bills.map(({ id, amount, at, ref }) => {
    const group = groups.get(amount.currency) ?? [];
    group.push(amount);
    groups.set(amount.currency, group);

    const quote = ref && versions.find((v) => v.id === ref.id && v.revision === ref.revision);
    if (
      ref &&
      (!quote || quote.day !== beijing.format(at) || (quote.billId !== null && quote.billId !== id))
    ) {
      throw new RangeError('invalid quote reference');
    }
    const value = base(amount, at, quote ?? undefined);
    if (value === null) {
      const key = [amount.currency, 'CNY', beijing.format(at)].join('/');
      missing.set(key, (missing.get(key) ?? 0) + 1);
    }
    return value;
  });
  return {
    total: consolidated(values),
    originals: [...groups].map(([currency, rows]) => sum(currency, rows)),
    missing: Object.fromEntries(missing),
  };
}

// Different accounts. Principal legs are gross amounts. Charge exactly one explicit fee.
function transfer(
  sent: Money,
  received: Money,
  fee?: { side: 'sender' | 'receiver'; cost: Money },
) {
  if (sent.minor <= 0 || received.minor <= 0) throw new RangeError('invalid principal');
  if (sent.currency === received.currency && sent.minor !== received.minor) {
    throw new RangeError('unequal principal');
  }
  if (fee && fee.cost.minor <= 0) throw new RangeError('invalid fee');
  const charge = (side: 'sender' | 'receiver') =>
    fee?.side === side ? [money(fee.cost.currency, -fee.cost.minor)] : [];
  const credit = sum(received.currency, [received, ...charge('receiver')]);
  if (credit.minor <= 0) throw new RangeError('no net credit');
  return {
    debit: sum(sent.currency, [money(sent.currency, -sent.minor), ...charge('sender')]),
    credit,
    expenses: fee ? [fee.cost] : [],
  };
}

describe('P3-06 · 原币精度与折算', () => {
  it('按原币精度读入，拒绝超精度、浮点型最小单位和不安全整数', () => {
    expect(original('JPY', '123')).toEqual(money('JPY', 123));
    expect(original('CNY', '0.1')).toEqual(money('CNY', 10));
    expect(original('KWD', '1.005')).toEqual(money('KWD', 1_005));
    expect(() => original('¥', '1')).toThrow('unsupported');
    expect(() => original('usd', '1')).toThrow('unsupported');
    expect(() => original('JPY', '1.0')).toThrow('precision');
    expect(() => original('USD', '1.001')).toThrow('precision');
    expect(() => original('CNY', '1e4')).toThrow('precision');
    expect(() => money('CNY', 1.1)).toThrow('unsafe');
    expect(() => original('CNY', '90071992547409.92')).toThrow('unsafe');
  });

  it('同精度异币也禁止直加，汇总和折算都检查安全整数范围', () => {
    const max = money('USD', Number.MAX_SAFE_INTEGER);
    expect(() => sum('CNY', [money('CNY', 100), money('USD', 100)])).toThrow('mixed');
    expect(() => sum('USD', [max, money('USD', 1)])).toThrow('unsafe');
    expect(() => base(max, first, jan)).toThrow('unsafe');
    expect(base(max, first, { ...jan, value: '1.000000000000' })).toEqual(
      money('CNY', Number.MAX_SAFE_INTEGER),
    );
  });

  it('先调整两端精度，恰好半分时正负对称、远离零舍入', () => {
    const yen = { ...jan, from: 'JPY', value: '0.045' } as const;
    expect(base(money('JPY', 1), first, yen)).toEqual(money('CNY', 5));
    expect(base(money('JPY', -1), first, yen)).toEqual(money('CNY', -5));
    expect(base(money('KWD', 1_005), first, { ...jan, from: 'KWD', value: '23.1' })).toEqual(
      money('CNY', 2_322),
    );
    expect(base(money('JPY', 1), first, { ...yen, value: '0.004' })).toEqual(money('CNY', 0));
  });

  it('逐单折算收支，按账户原币余额折算资产，两者的舍入位置不同', () => {
    const rate: Quote = { ...jan, from: 'JPY', value: '0.045' };
    const rows = [money('JPY', 1), money('JPY', 1)];
    expect(consolidated(rows.map((row) => base(row, first, rate)))).toEqual(money('CNY', 10));
    expect(base(sum('JPY', rows), first, rate)).toEqual(money('CNY', 9));
  });

  it('拒绝倒置币对、零、负数和超出十二位小数的报价', () => {
    const usd = money('USD', 100);
    expect(() => base(usd, first, { ...jan, from: 'CNY', to: 'USD' })).toThrow('wrong pair');
    for (const value of ['0', '-1', '1.0000000000001']) {
      expect(() => base(usd, first, { ...jan, value })).toThrow(RangeError);
    }
  });

  it('非法日期或非文本报价应报错，有效但不适用的日价才视为缺价', () => {
    const usd = original('USD', '1');
    for (const day of ['2026-02-29', '2026-13-01', '2026-1-31', '2026-01-31T00:00:00Z']) {
      expect(() => base(usd, first, { ...jan, day })).toThrow(RangeError);
    }
    expect(() => base(usd, next, { ...jan, value: '0' })).toThrow(RangeError);
    expect(() => digits(7.1, 12)).toThrow(RangeError);
    expect(base(usd, next, jan)).toBeNull();
  });

  it('北京时间跨月后退款按到账日计入，次日估值不改写原支出', () => {
    const expense = base(original('USD', '10'), first, jan);
    const refund = base(original('USD', '3'), next, feb);
    expect(expense).toEqual(money('CNY', 7_100));
    expect(refund).toEqual(money('CNY', 2_190));
    expect(base(original('USD', '10'), next, feb)).toEqual(money('CNY', 7_300));
    expect(base(original('USD', '10'), first, jan)).toEqual(expense);
  });

  it('单笔确认的对账单报价和已锁定的日价均不随同日估值更正而漂移', () => {
    const amount = original('USD', '10');
    const statement: Quote = { ...jan, source: 'statement', value: '7.09' };
    const daily = new Map([[jan.day, jan]]);
    const bind = (receipt?: Quote) => receipt ?? daily.get(beijing.format(first));
    const fromStatement = bind(statement);
    const fromDaily = bind();
    daily.set(jan.day, { ...jan, value: '7.15' });
    expect(base(amount, first, fromStatement)).toEqual(money('CNY', 7_090));
    expect(base(amount, first, fromDaily)).toEqual(money('CNY', 7_100));
    expect(base(amount, first, daily.get(jan.day))).toEqual(money('CNY', 7_150));
  });

  it('按币对和北京日期列出缺价笔数，补价只绑定已核对的原单', () => {
    const locked: Version = { ...jan, id: 'daily', revision: 1, billId: null };
    const corrected = { ...locked, revision: 2, value: '7.15' };
    const versions = [corrected, locked];
    const paid: Bill = {
      id: 'a',
      amount: original('USD', '1'),
      at: first,
      ref: { id: 'daily', revision: 1 },
    };
    const missing: Bill = { ...paid, id: 'b', ref: null };
    const bills = [
      paid,
      missing,
      { ...missing, id: 'c' },
      { ...missing, id: 'd', at: next },
      { ...missing, id: 'e', amount: original('JPY', '1') },
      { ...missing, id: 'f', amount: original('CNY', '0.01') },
    ];
    expect(report(bills, versions)).toEqual({
      total: null,
      originals: [money('USD', 400), money('JPY', 1), money('CNY', 1)],
      missing: { 'USD/CNY/2026-01-31': 2, 'USD/CNY/2026-02-01': 1, 'JPY/CNY/2026-01-31': 1 },
    });
    const bound = { ...missing, ref: { id: 'daily', revision: 2 } };
    expect(report([paid, bound], versions).total).toEqual(money('CNY', 1_425));
    expect(report([paid, missing], versions).total).toBeNull();
    expect(report([{ ...paid, amount: original('USD', '2') }], versions).total).toEqual(
      money('CNY', 1_420),
    );
    expect(() => report([paid], [corrected])).toThrow('reference');
    expect(() => report([{ ...paid, at: next }], versions)).toThrow('reference');
  });

  it('单笔对账单报价不能借给另一笔交易，估值仍按日价', () => {
    const quote: Version = {
      ...jan,
      id: 'receipt',
      revision: 1,
      billId: 'one',
      source: 'statement',
      value: '7.09',
    };
    const bill: Bill = {
      id: 'one',
      amount: original('USD', '10'),
      at: first,
      ref: { id: 'receipt', revision: 1 },
    };
    expect(report([bill], [quote]).total).toEqual(money('CNY', 7_090));
    expect(() => report([{ ...bill, id: 'two' }], [quote])).toThrow('reference');
    expect(base(bill.amount, first, jan)).toEqual(money('CNY', 7_100));
  });

  it('账户原币余额互相抵消也不能掩盖资产与负债同时缺价', () => {
    const accounts = [money('USD', 1), money('USD', -1)];
    expect(sum('USD', accounts).minor).toBe(0);
    expect(consolidated(accounts.map((amount) => base(amount, first)))).toBeNull();
    expect(accounts.map((amount) => base(amount, first, jan)?.minor)).toEqual([7, -7]);
  });

  it('逐单舍入后沿用四用途既有顺序分配，包含折算为零的正数', () => {
    const ratios = { growth: 2500, reserve: 2500, essentials: 2500, joy: 2500 };
    const refund = base(original('USD', '0.01'), first, jan)!;
    expect(refund.minor).toBe(7);
    expect(allocateFundIncomeCents(refund.minor, ratios)).toEqual({
      growth: 2,
      reserve: 2,
      essentials: 2,
      joy: 1,
    });
    const tiny = base(money('JPY', 1), first, { ...jan, from: 'JPY', value: '0.004' })!;
    expect(allocateFundIncomeCents(tiny.minor, ratios)).toEqual({
      growth: 0,
      reserve: 0,
      essentials: 0,
      joy: 0,
    });
  });

  it('非零金额缺价时保留原币，合计不可用，拒绝套用前日或未来报价', () => {
    const usd = money('USD', -123);
    expect(base(usd, first, feb)).toBeNull();
    expect(base(usd, next, jan)).toBeNull();
    expect(consolidated([money('CNY', 100), base(usd, next)])).toBeNull();
    expect(sum('USD', [usd])).toEqual(money('USD', -123));
    expect(base(money('USD', 0), next)).toEqual(money('CNY', 0));
    expect(consolidated([])).toEqual(money('CNY', 0));
  });
});

describe('P3-06 · 换汇与费用', () => {
  it('转出 100 美元、转入 710 元，另付 1 美元手续费，只产生一笔费用', () => {
    const fx = transfer(original('USD', '100'), original('CNY', '710'), {
      side: 'sender',
      cost: original('USD', '1'),
    });
    expect(fx).toEqual({
      debit: money('USD', -10_100),
      credit: money('CNY', 71_000),
      expenses: [money('USD', 100)],
    });
    expect(consolidated([base(fx.debit, first, jan), fx.credit])).toEqual(money('CNY', -710));
    expect(consolidated(fx.expenses.map((fee) => base(fee, first, jan)))).toEqual(
      money('CNY', 710),
    );
  });

  it('收款端净到账 708 元、扣费 2 元，先还原毛额，点差不自动生成费用', () => {
    const sent = original('USD', '100');
    const net = original('CNY', '708');
    const cost = original('CNY', '2');
    const fx = transfer(sent, sum('CNY', [net, cost]), { side: 'receiver', cost });
    expect(fx).toEqual({ debit: money('USD', -10_000), credit: net, expenses: [cost] });
    const spread = transfer(sent, net);
    expect(consolidated([base(spread.debit, first, jan), spread.credit])).toEqual(
      money('CNY', -200),
    );
    expect(spread.expenses).toEqual([]);
  });

  it('转出实扣含费时还原本金，成交比例按两端精度计算，缺价不多计费用', () => {
    const charged = original('USD', '10.01');
    const cost = original('USD', '0.01');
    const sent = sum('USD', [charged, money('USD', -cost.minor)]);
    const received = original('JPY', '1500');
    const fx = transfer(sent, received, { side: 'sender', cost });
    expect(fx.debit).toEqual(money('USD', -1_001));
    expect(fx.credit).toEqual(money('JPY', 1_500));
    expect(fx.expenses).toEqual([cost]);
    const numerator = BigInt(received.minor) * 10n ** BigInt(scale[sent.currency]);
    const denominator = BigInt(sent.minor) * 10n ** BigInt(scale[received.currency]);
    expect(numerator).toBe(150n * denominator);
    expect(consolidated([base(fx.debit, first, jan), base(fx.credit, first)])).toBeNull();
    expect(base(cost, first, jan)).toEqual(money('CNY', 7));
    expect(base(sent, first, jan)).toEqual(money('CNY', 7_100));
  });

  it('两个外币端均无基准报价时仍能核对两端原币余额', () => {
    const fx = transfer(original('USD', '10'), original('JPY', '1500'));
    expect(fx).toEqual({ debit: money('USD', -1_000), credit: money('JPY', 1_500), expenses: [] });
    expect(consolidated([base(fx.debit, first), base(fx.credit, first)])).toBeNull();
  });

  it('拒绝本金为零、同币本金不等、费用币种错误和净到账非正', () => {
    const sent = money('USD', 100);
    const received = money('CNY', 710);
    expect(() => transfer(sent, money('JPY', 0))).toThrow('principal');
    expect(() => transfer(sent, money('USD', 99))).toThrow('unequal');
    expect(() => transfer(sent, received, { side: 'sender', cost: received })).toThrow('mixed');
    expect(() => transfer(sent, received, { side: 'receiver', cost: received })).toThrow('credit');
    expect(() => transfer(sent, received, { side: 'sender', cost: money('USD', 0) })).toThrow(
      'fee',
    );
    expect(() =>
      transfer(money('USD', Number.MAX_SAFE_INTEGER), received, { side: 'sender', cost: sent }),
    ).toThrow('unsafe');
  });
});

describe('P3-06 · 旧人民币逐分一致', () => {
  it('旧分值直接映射，覆盖负数、零与安全整数边界，不依赖报价', () => {
    const max = Number.MAX_SAFE_INTEGER;
    for (const cents of [-max, -100, -1, 0, 1, 99, 100, max]) {
      expect(base(money('CNY', cents), first)).toEqual({ currency: 'CNY', minor: cents });
    }
  });

  it('人民币 CSV 读写与原币算法逐分一致，保留旧文件前导零', () => {
    for (const text of [
      '000.01',
      '01.2',
      '100',
      '90071992547409.85',
      '90071992547409.90',
      '90071992547409.91',
    ]) {
      const cents = original('CNY', text).minor;
      expect(parseCsvAmountCents(text)).toBe(cents);
      expect(parseCsvAmountCents(formatCents(cents))).toBe(cents);
    }
  });

  it('借入本金改善负余额，待还本金等额增加，净额和收支均不变', () => {
    const accountId = 'card';
    const principal = original('CNY', '100.01');
    const opening = money('CNY', -12_345);
    const leg = loanMovement(
      { direction: 'borrow', date: first, accountId, principalCents: principal.minor },
      false,
    );
    const legacy = computeAccountBalances({
      accounts: [
        { id: accountId, initialBalanceCents: opening.minor },
        { id: loanPositions.borrow.id, initialBalanceCents: 0 },
      ],
      salaries: [],
      transactions: [],
      loanMovements: [leg],
    });
    expect(legacy).toMatchObject([
      { balanceCents: sum('CNY', [opening, principal]).minor, incomeCents: 0, expenseCents: 0 },
      { balanceCents: -principal.minor, incomeCents: 0, expenseCents: 0 },
    ]);
    expect(computeBalanceSheet(legacy)).toEqual({
      assetsCents: 0,
      liabilitiesCents: 12_345,
      netCents: opening.minor,
    });
  });

  it('核对现有余额、净资产与历史曲线，两笔支出和一张退款收入单分别入账', () => {
    const accountId = 'a';
    const input = {
      accounts: [
        { id: accountId, initialBalanceCents: 0 },
        { id: 'b', initialBalanceCents: 0 },
      ],
      salaries: [{ accountId, amountCents: 800_000, date: first }],
      transactions: [
        {
          id: 'x',
          accountId,
          amountCents: 6_000,
          categoryId: 'food',
          type: TYPE_EXPENSE,
          date: first,
        },
        {
          id: 'y',
          accountId,
          amountCents: 4_000,
          categoryId: 'food',
          type: TYPE_EXPENSE,
          date: first,
        },
        {
          id: 'r',
          accountId: 'b',
          amountCents: 3_000,
          categoryId: 'refund',
          type: TYPE_INCOME,
          isRefund: true,
          date: next,
        },
      ],
      transfers: [{ fromAccountId: 'a', toAccountId: 'b', amountCents: 1_001, date: first }],
      adjustments: [{ accountId, amountCents: -1, date: first, reversedAt: next }],
    };
    // The existing balance API accepts only active adjustments. Historical replay sees both instants.
    const legacy = computeAccountBalances({ ...input, adjustments: [] });
    const history = computeNetAssetHistory(input, [first, next]);
    const pay = original('CNY', '8000');
    const expenses = [original('CNY', '60'), original('CNY', '40')];
    const refund = original('CNY', '30');
    const principal = original('CNY', '10.01');
    const { debit, credit } = transfer(principal, principal);
    const gross = sum('CNY', expenses);
    const income = sum('CNY', [pay, refund]);
    const a = sum('CNY', [pay, money('CNY', -gross.minor), debit]);
    const b = sum('CNY', [refund, credit]);
    expect(legacy.map((row) => row.balanceCents)).toEqual([a.minor, b.minor]);
    expect(legacy).toMatchObject([
      { salaryCents: pay.minor, expenseCents: gross.minor, transferOutCents: principal.minor },
      { incomeCents: refund.minor, transferInCents: principal.minor },
    ]);
    expect(income.minor).toBe(803_000);
    expect(gross.minor - refund.minor).toBe(7_000);
    expect(sum('CNY', [a, b]).minor).toBe(793_000);
    expect(computeBalanceSheet(legacy).netCents).toBe(income.minor - gross.minor);
    expect(history.map((point) => point.netCents)).toEqual([789_999, 793_000]);
  });
});
