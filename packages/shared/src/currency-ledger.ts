import {
  convertToCny,
  currencyMoney,
  currencyTransfer,
  dailyExchangeRates,
  exchangeDay,
  type Currency,
  type Money,
  type QuoteVersion,
} from './currency.js';

export type CurrencyAccount = Readonly<{ id: string; opening: Money }>;
export type CurrencyPosting =
  | Readonly<{
      kind: 'income' | 'expense' | 'salary' | 'adjustment' | 'loan' | 'investment';
      accountId: string;
      amount: Money;
    }>
  | Readonly<{
      kind: 'transfer';
      fromAccountId: string;
      toAccountId: string;
      sent: Money;
      received: Money;
      fee?: { side: 'sender' | 'receiver'; cost: Money };
    }>;

function accumulator({ id, opening }: CurrencyAccount) {
  return {
    accountId: id,
    opening: currencyMoney(opening.currency, opening.minor),
    income: 0n,
    expense: 0n,
    salary: 0n,
    adjustment: 0n,
    loan: 0n,
    investment: 0n,
    transferIn: 0n,
    transferOut: 0n,
  };
}

/**
 * Replay the supplied live facts in account currency. A refund is one income posting,
 * regardless of its links. A transfer carries gross legs and its fee exactly once.
 * Callers choose the time cut and reverse adjustments before passing in the facts.
 */
export function currencyAccountFlows(
  accounts: readonly CurrencyAccount[],
  postings: Iterable<CurrencyPosting>,
) {
  const rows = new Map<string, ReturnType<typeof accumulator>>();
  for (const account of accounts) {
    if (typeof account.id !== 'string' || !account.id || rows.has(account.id))
      throw new RangeError('invalid account id');
    rows.set(account.id, accumulator(account));
  }
  function owner(id: string, amount: Money) {
    const row = rows.get(id);
    if (!row || row.opening.currency !== amount.currency)
      throw new RangeError('account or currency mismatch');
    currencyMoney(amount.currency, amount.minor);
    return row;
  }

  for (const entry of postings) {
    if (entry.kind === 'transfer') {
      if (entry.fromAccountId === entry.toAccountId) throw new RangeError('same account');
      const sender = owner(entry.fromAccountId, entry.sent);
      const receiver = owner(entry.toAccountId, entry.received);
      // Enforce the same principal, fee currency, debit and net-credit bounds as preview.
      currencyTransfer(entry.sent, entry.received, entry.fee);
      sender.transferOut += BigInt(entry.sent.minor);
      receiver.transferIn += BigInt(entry.received.minor);
      if (entry.fee) {
        const payer = entry.fee.side === 'sender' ? sender : receiver;
        payer.expense += BigInt(entry.fee.cost.minor);
      }
      continue;
    }
    const row = owner(entry.accountId, entry.amount);
    const minor = BigInt(entry.amount.minor);
    switch (entry.kind) {
      case 'income':
      case 'expense':
      case 'salary':
        if (minor <= 0n) throw new RangeError('expected positive amount');
        break;
      case 'adjustment':
        break;
      case 'loan':
      case 'investment':
        if (entry.amount.currency !== 'CNY') throw new RangeError('CNY required');
        break;
      default:
        throw new RangeError('unknown posting kind');
    }
    row[entry.kind] += minor;
  }

  return Array.from(rows.values(), (row) => {
    const amount = (minor: bigint) => currencyMoney(row.opening.currency, minor);
    return {
      accountId: row.accountId,
      opening: row.opening,
      income: amount(row.income),
      expense: amount(row.expense),
      salary: amount(row.salary),
      adjustment: amount(row.adjustment),
      loan: amount(row.loan),
      investment: amount(row.investment),
      transferIn: amount(row.transferIn),
      transferOut: amount(row.transferOut),
      balance: amount(
        BigInt(row.opening.minor) +
          row.income -
          row.expense +
          row.salary +
          row.adjustment +
          row.loan +
          row.investment +
          row.transferIn -
          row.transferOut,
      ),
    };
  });
}

/** Value each included balance at the supplied instant, never netting before rounding. */
export function currencyBalanceSheet(
  balances: readonly { accountId: string; balance: Money }[],
  at: number,
  versions: readonly QuoteVersion[],
) {
  const rates = dailyExchangeRates(at, versions);
  const day = exchangeDay(at);
  const ids = new Set<string>();
  const missing = new Map<string, number>();
  const originals = new Map<Currency, { assets: bigint; liabilities: bigint }>();
  let assets = 0n;
  let liabilities = 0n;
  let missingAssets = false;
  let missingLiabilities = false;
  const items = balances.map(({ accountId, balance }) => {
    if (typeof accountId !== 'string' || !accountId || ids.has(accountId))
      throw new RangeError('invalid account id');
    ids.add(accountId);
    const rate = balance.minor === 0 ? undefined : rates.get(balance.currency);
    const value = convertToCny(balance, at, rate);
    const group = originals.get(balance.currency) ?? { assets: 0n, liabilities: 0n };
    if (balance.minor >= 0) group.assets += BigInt(balance.minor);
    else group.liabilities -= BigInt(balance.minor);
    originals.set(balance.currency, group);
    if (value === null) {
      const pair = [balance.currency, 'CNY', day].join('/');
      missing.set(pair, (missing.get(pair) ?? 0) + 1);
      if (balance.minor > 0) missingAssets = true;
      else missingLiabilities = true;
    } else if (value.minor >= 0) assets += BigInt(value.minor);
    else liabilities -= BigInt(value.minor);
    const ref = rate ? { id: rate.id, revision: rate.revision } : null;
    return { accountId, balance, value, ref };
  });
  return {
    at,
    items,
    originals: Array.from(originals, ([currency, group]) => ({
      assets: currencyMoney(currency, group.assets),
      liabilities: currencyMoney(currency, group.liabilities),
      net: currencyMoney(currency, group.assets - group.liabilities),
    })),
    assets: missingAssets ? null : currencyMoney('CNY', assets),
    liabilities: missingLiabilities ? null : currencyMoney('CNY', liabilities),
    net: missing.size ? null : currencyMoney('CNY', assets - liabilities),
    missing: Object.fromEntries(missing),
  };
}
