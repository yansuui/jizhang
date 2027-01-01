/** CNY only. One holding is identified by its settlement account and exact instrument name. */
export interface InvestmentEvent {
  readonly revision: number;
  readonly accountId: string;
  readonly name: string;
  readonly date: number;
  readonly kind: 'buy' | 'sell' | 'dividend' | 'quote';
  readonly quantityMicros: number;
  readonly amountCents: number;
  readonly feeCents: number;
  readonly priceCents: number;
}

export interface InvestmentChange {
  readonly accountId: string;
  readonly date: number;
  readonly amountCents: number;
}

const scale = 1_000_000n;
function safe(value: bigint): number {
  const v = Number(value);
  if (!Number.isSafeInteger(v)) throw new RangeError('投资金额或份额超出安全范围。');
  return v;
}

export function requireInvestmentEvent(event: InvestmentEvent) {
  const { date, revision, quantityMicros, amountCents, feeCents, priceCents, kind } = event;
  if (
    ![date, revision, quantityMicros, amountCents, feeCents, priceCents].every(
      (value) => Number.isSafeInteger(value) && value >= 0,
    ) ||
    !date ||
    !revision ||
    !event.accountId ||
    !event.name.trim()
  ) {
    throw new RangeError('请核对投资时间、金额、标的与份额。');
  }
  if (kind === 'buy' || kind === 'sell') {
    if (quantityMicros && amountCents && !priceCents && (kind === 'buy' || feeCents <= amountCents))
      return;
  } else if (!quantityMicros && !feeCents) {
    if (kind === 'dividend' && amountCents && !priceCents) return;
    if (kind === 'quote' && !amountCents) return;
  }
  throw new RangeError('请核对成交额、交易费、份额、分红和报价。');
}

export function holdingAccountId(accountId: string) {
  return 'holding:' + accountId;
}

function replay(events: InvestmentEvent[]) {
  events.sort((a, b) => a.date - b.date || a.revision - b.revision);
  const { accountId, name } = events[0]!;
  let quantity = 0n,
    cost = 0n,
    fees = 0n,
    dividends = 0n,
    realized = 0n;
  let priceCents: number | null = null;
  let priceAt: number | null = null;
  let value = 0n;
  const entries = events.map((event) => {
    const units = BigInt(event.quantityMicros),
      amount = BigInt(event.amountCents),
      fee = BigInt(event.feeCents);
    const previous = value;
    let cash = 0n,
      soldCost = 0n,
      gain = 0n;
    if (event.kind === 'buy') {
      quantity += units;
      cash = -amount - fee;
      cost -= cash;
    } else if (event.kind === 'sell') {
      if (units > quantity) throw new RangeError('卖出时持仓不足，请按实际时间核对全部交易。');
      // Moving average, rounded half up once. A final sale releases the exact remainder.
      soldCost = (cost * units + quantity / 2n) / quantity;
      quantity -= units;
      cost -= soldCost;
      cash = amount - fee;
      gain = cash - soldCost;
      if (!quantity) {
        priceCents = null;
        priceAt = null;
      }
    } else if (event.kind === 'dividend') {
      // A distribution may arrive after liquidation. It still requires a prior purchase.
      if (events[0]!.kind !== 'buy') throw new RangeError('分红前没有买入记录。');
      dividends += amount;
      cash = gain = amount;
    } else {
      if (!quantity) throw new RangeError('请核对报价时的持仓。');
      priceCents = event.priceCents;
      priceAt = event.date;
    }
    fees += fee;
    realized += gain;
    safe(realized);
    // Never infer a quote from a trade or use a future price to revalue an earlier snapshot.
    value = priceCents === null ? cost : (quantity * BigInt(priceCents) + scale / 2n) / scale;
    return {
      ...event,
      cashCents: safe(cash),
      soldCostCents: safe(soldCost),
      realizedCents: safe(gain),
      remainingMicros: safe(quantity),
      remainingCostCents: safe(cost),
      valueCents: safe(value),
      valueChangeCents: safe(value - previous),
      missingPrice: quantity > 0n && priceCents === null,
    };
  });
  const missing = quantity > 0n && priceCents === null;
  return {
    accountId,
    name,
    quantityMicros: safe(quantity),
    costCents: safe(cost),
    feeCents: safe(fees),
    dividendCents: safe(dividends),
    realizedCents: safe(realized),
    priceCents,
    priceAt,
    valueCents: safe(value),
    marketValueCents: missing ? null : safe(value),
    unrealizedCents: missing ? null : safe(value - cost),
    totalGainCents: missing ? null : safe(realized + value - cost),
    entries,
  };
}

export type InvestmentPosition = ReturnType<typeof replay>;

export function investmentTotals(items: readonly InvestmentPosition[]) {
  const missingPriceCount = items.filter((p) => p.marketValueCents === null).length;
  const sum = (key: 'valueCents' | 'costCents' | 'feeCents' | 'dividendCents' | 'realizedCents') =>
    safe(items.reduce((s, p) => s + BigInt(p[key]), 0n));
  const valueCents = sum('valueCents'),
    costCents = sum('costCents'),
    realizedCents = sum('realizedCents');
  const unrealizedCents = missingPriceCount ? null : valueCents - costCents;
  return {
    valueCents,
    costCents,
    realizedCents,
    missingPriceCount,
    feeCents: sum('feeCents'),
    dividendCents: sum('dividendCents'),
    marketValueCents: missingPriceCount ? null : valueCents,
    unrealizedCents,
    totalGainCents:
      unrealizedCents === null ? null : safe(BigInt(realizedCents) + BigInt(unrealizedCents)),
  };
}

/** Backfills restate subsequent cost, realized gains and valuations in effective time order. */
export function computeInvestments(events: readonly InvestmentEvent[]) {
  const groups = new Map<string, InvestmentEvent[]>();
  const revisions = new Set<number>();
  for (const event of events) {
    requireInvestmentEvent(event);
    if (revisions.has(event.revision)) throw new RangeError('投资记录编号重复。');
    revisions.add(event.revision);
    const key = JSON.stringify([event.accountId, event.name]);
    const group = groups.get(key);
    if (group) group.push(event);
    else groups.set(key, [event]);
  }
  return Array.from(groups.values(), replay);
}

/** Separate inventory and cash legs, without manufacturing a transfer or a daily bill. */
export function investmentChanges(items: readonly InvestmentPosition[]): InvestmentChange[] {
  const changes: InvestmentChange[] = [];
  for (const { accountId, entries } of items) {
    for (const { date, cashCents, valueChangeCents } of entries) {
      if (cashCents) changes.push({ accountId, date, amountCents: cashCents });
      if (valueChangeCents)
        changes.push({
          accountId: holdingAccountId(accountId),
          date,
          amountCents: valueChangeCents,
        });
    }
  }
  return changes;
}
