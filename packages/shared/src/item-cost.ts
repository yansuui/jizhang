/** Cost of ownership and estimated value stay separate from account activity. */
export interface ItemCostSettings {
  readonly method: 'none' | 'straightLine';
  readonly usefulLifeDays: number | null;
  readonly residualCents: number;
  readonly repairCents: number;
}

export interface ItemCostInput extends ItemCostSettings {
  readonly purchasePriceCents: number | null;
  readonly heldDays: number;
  /** Null while a linked refund has no reliable allocation. */
  readonly refundCents: number | null;
  /** Zero for open/retired items. Null for a sale with unknown proceeds. */
  readonly recoveryCents: number | null;
}

export interface ItemCostResult {
  readonly netCostCents: number | null;
  readonly dailyCostCents: number | null;
  readonly estimatedValueCents: number | null;
  readonly depreciatedCents: number | null;
}

export const MAX_ITEM_USEFUL_LIFE_DAYS = 36_500;

/** Round a ratio to cents, breaking ties toward positive infinity like Math.round. */
function roundedCents(amount: bigint, days: number): number {
  const divisor = BigInt(days);
  return Number(
    amount < 0n ? -((-amount + (divisor - 1n) / 2n) / divisor) : (amount + divisor / 2n) / divisor,
  );
}

export function calculateItemCost(input: ItemCostInput): ItemCostResult {
  const {
    heldDays,
    purchasePriceCents,
    repairCents,
    refundCents,
    recoveryCents,
    method,
    usefulLifeDays,
    residualCents,
  } = input;
  for (const value of [
    heldDays,
    repairCents,
    residualCents,
    purchasePriceCents ?? 0,
    recoveryCents ?? 0,
    refundCents ?? 0,
  ]) {
    if (!Number.isSafeInteger(value) || value < 0) {
      throw new RangeError('物品成本和持有天数必须为非负安全整数。');
    }
  }
  if (
    method === 'none'
      ? usefulLifeDays !== null
      : method !== 'straightLine' ||
        usefulLifeDays === null ||
        !Number.isSafeInteger(usefulLifeDays) ||
        usefulLifeDays < 1 ||
        usefulLifeDays > MAX_ITEM_USEFUL_LIFE_DAYS
  ) {
    throw new RangeError('直线折旧的使用天数须在 1 至 36500 之间，不折旧时留空。');
  }
  // A linked refund can disappear. The original purchase plus repairs must stay representable.
  if (purchasePriceCents !== null && !Number.isSafeInteger(purchasePriceCents + repairCents)) {
    throw new RangeError('购入金额和维修费合计超出安全整数范围。');
  }
  if (purchasePriceCents === null || refundCents === null) {
    return {
      netCostCents: null,
      dailyCostCents: null,
      estimatedValueCents: null,
      depreciatedCents: null,
    };
  }

  const basis = purchasePriceCents - refundCents;
  if (basis < 0) throw new RangeError('退款不能超过物品购入金额。');
  // A newly attributed refund can reduce the basis below the original residual.
  const depreciatedCents =
    usefulLifeDays === null
      ? 0
      : roundedCents(
          BigInt(Math.max(0, basis - residualCents)) * BigInt(Math.min(heldDays, usefulLifeDays)),
          usefulLifeDays,
        );
  const netCostCents = recoveryCents === null ? null : basis + repairCents - recoveryCents;
  return {
    netCostCents,
    dailyCostCents:
      netCostCents === null || heldDays === 0 ? null : roundedCents(BigInt(netCostCents), heldDays),
    estimatedValueCents: basis - depreciatedCents,
    depreciatedCents,
  };
}
