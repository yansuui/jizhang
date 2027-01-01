/** One Beijing calendar month. Cash flow covers all accounts, debt uses the asset overview scope. */
export interface SpendingHealthMonth {
  readonly month: string;
  readonly from: number;
  readonly to: number;
  readonly activeDays: number;
  readonly incomeCents: number;
  readonly refundIncomeCents: number;
  readonly expenseCents: number;
  readonly limitCents: number | null;
  readonly debt: { readonly openingCents: number; readonly closingCents: number } | null;
}

// Truncate toward zero to hundredths of one percent, just as monthly budget usage does.
// An extreme ratio may be unsafe even though both source amounts are exact.
function basisPoints(amount: number, base: number): number | null {
  if (!base) return null;
  const value = Number((BigInt(amount) * 10_000n) / BigInt(base));
  return Number.isSafeInteger(value) ? value : null;
}

function change(current: number | null, previous: number | null): number | null {
  if (current === null || previous === null) return null;
  const delta = current - previous;
  return Number.isSafeInteger(delta) ? delta : null;
}

/** Descriptive measures only. Never bridge a gap, score missing data or annualize an open month. */
export function spendingHealth(months: readonly SpendingHealthMonth[], now: number) {
  return months
    .map(({ limitCents, debt, ...row }) => {
      const { incomeCents, expenseCents, refundIncomeCents, activeDays, from, to } = row;
      const amounts = [incomeCents, expenseCents, refundIncomeCents];
      if (limitCents !== null) amounts.push(limitCents);
      if (debt) amounts.push(debt.openingCents, debt.closingCents);
      if (
        amounts.some((value) => !Number.isSafeInteger(value) || value < 0) ||
        refundIncomeCents > incomeCents ||
        !Number.isInteger(activeDays) ||
        activeDays < 0 ||
        activeDays > (to - from) / 86_400_000 ||
        (activeDays === 0) !== (!incomeCents && !expenseCents) ||
        ![from, to, now].every(Number.isSafeInteger) ||
        from > now ||
        from >= to
      ) {
        throw new RangeError('消费健康度的月份或金额无效。');
      }

      const closed = now >= to;
      const surplusCents = incomeCents - expenseCents;
      const surplusBps =
        closed && activeDays >= 2 && incomeCents > refundIncomeCents
          ? basisPoints(surplusCents, incomeCents)
          : null;
      const budget =
        limitCents === null
          ? null
          : {
              limitCents,
              remainingCents: limitCents - expenseCents,
              usageBps: activeDays ? basisPoints(expenseCents, limitCents) : null,
            };
      const liabilities = debt && {
        ...debt,
        at: Math.min(to - 1, now),
        changeCents: debt.closingCents - debt.openingCents,
      };
      return { ...row, closed, surplusCents, surplusBps, budget, liabilities };
    })
    .map((point, index, points) => {
      const previous = points[index - 1];
      const comparable =
        previous &&
        previous.to === point.from &&
        previous.closed &&
        point.closed &&
        previous.activeDays >= 2 &&
        point.activeDays >= 2;
      return {
        ...point,
        surplusChangeBps: comparable ? change(point.surplusBps, previous.surplusBps) : null,
        budgetChangeBps: comparable
          ? change(point.budget?.usageBps ?? null, previous.budget?.usageBps ?? null)
          : null,
      };
    });
}
