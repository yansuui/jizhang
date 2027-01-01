export interface BudgetHistoryMonth {
  month: string;
  expenseCents: number;
  incomeExcludingRefundsCents: number;
}

export interface BudgetSuggestionInput {
  month: string;
  history: readonly BudgetHistoryMonth[];
  usedCents: number;
  categoryTotalCents: number;
  fixed: { actualCents: number; pendingCents: number; ungeneratedCents: number };
  savings: { dueDay: string; gapCents: number; overdue: boolean } | null;
}

function money(value: number) {
  if (!Number.isSafeInteger(value) || value < 0)
    throw new RangeError('预算金额须为非负安全整数分。');
  return value;
}

function monthIndex(month: string) {
  if (!/^\d{4}-(0[1-9]|1[0-2])$/.test(month)) throw new RangeError('预算月份无效。');
  return Number(month.slice(0, 4)) * 12 + Number(month.slice(5));
}

function average(values: number[]) {
  // Three valid months can have a sum larger than the wire format supports.
  return Number(values.reduce((sum, value) => sum + BigInt(value), 0n) / 3n);
}

function savingsPlan(month: number, savings: BudgetSuggestionInput['savings']) {
  if (!savings) return null;
  const gap = BigInt(money(savings.gapCents));
  const due = monthIndex(savings.dueDay.slice(0, 7));
  if (savings.overdue ? due > month : due < month) throw new RangeError('目标日期与月份不符。');
  const months = savings.overdue ? 0 : due - month + 1;
  const monthlyCents = months ? Number((gap + BigInt(months - 1)) / BigInt(months)) : null;
  return { ...savings, months, monthlyCents };
}

/** The three floors overlap. In particular an unconfirmed charge may already be in an import. */
export function budgetSuggestions(input: BudgetSuggestionInput) {
  const { history, fixed } = input;
  const month = monthIndex(input.month);
  if (
    history.length !== 3 ||
    history.some((item, index) => monthIndex(item.month) !== month + index - 3)
  )
    throw new RangeError('需要此前三个连续自然月。');
  const expenses = history.map((item) => money(item.expenseCents)).sort((a, b) => a - b);
  const incomes = history.map((item) => money(item.incomeExcludingRefundsCents));
  const fixedCents = money(
    money(fixed.actualCents) + money(fixed.pendingCents) + money(fixed.ungeneratedCents),
  );
  if (fixed.actualCents > input.usedCents) throw new RangeError('请核对已关联的固定支出。');
  const floorCents = Math.max(money(input.usedCents), money(input.categoryTotalCents), fixedCents);
  const averageIncomeCents = incomes.includes(0) ? null : average(incomes);
  const goal = savingsPlan(month, input.savings);
  const goalCapCents =
    goal?.monthlyCents && averageIncomeCents !== null
      ? Math.max(0, averageIncomeCents - goal.monthlyCents)
      : null;

  const options: { choice: 'mean' | 'median'; referenceCents: number; totalCents: number }[] = [];
  if (!expenses.includes(0)) {
    for (const choice of ['mean', 'median'] as const) {
      const referenceCents = choice === 'mean' ? average(expenses) : expenses[1]!;
      const totalCents = Math.max(
        floorCents,
        Math.min(referenceCents, goalCapCents ?? referenceCents),
      );
      if (!options.some((item) => item.totalCents === totalCents))
        options.push({ choice, referenceCents, totalCents });
    }
  }
  return { fixedCents, floorCents, averageIncomeCents, goal, goalCapCents, options };
}
