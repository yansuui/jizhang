import { describe, expect, it } from 'vitest';
import { budgetSuggestions, type BudgetSuggestionInput } from '../src/index.js';

function sample(): BudgetSuggestionInput {
  return {
    month: '2027-01',
    history: [100, 200, 601].map((expenseCents, index) => ({
      month: '2026-' + (10 + index),
      expenseCents,
      incomeExcludingRefundsCents: 500,
    })),
    usedCents: 70,
    categoryTotalCents: 10,
    fixed: { actualCents: 50, pendingCents: 10, ungeneratedCents: 20 },
    savings: { dueDay: '2027-03-15', gapCents: 601, overdue: false },
  };
}
describe('budget suggestions in cents', () => {
  it('compares overlapping floors and rounds income down, goal up', () => {
    const data = sample();
    data.history[1]!.incomeExcludingRefundsCents++;
    expect(budgetSuggestions(data)).toMatchObject({
      fixedCents: 80,
      floorCents: 80,
      averageIncomeCents: 500,
      goalCapCents: 299,
      goal: { months: 3, monthlyCents: 201 },
      options: [
        { choice: 'mean', referenceCents: 300, totalCents: 299 },
        { choice: 'median', referenceCents: 200, totalCents: 200 },
      ],
    });
  });
  it('retains a single result if reservations or amounts already spent exceed the savings cap', () => {
    for (const edit of [
      { categoryTotalCents: 400 },
      { usedCents: 400 },
      { fixed: { actualCents: 50, pendingCents: 350, ungeneratedCents: 0 } },
    ]) {
      expect(budgetSuggestions({ ...sample(), ...edit }).options).toEqual([
        { choice: 'mean', referenceCents: 300, totalCents: 400 },
      ]);
    }
  });
  it('does not treat missing expenses as zero or project income across a missing month', () => {
    const data = sample();
    data.history[0]!.incomeExcludingRefundsCents = 0;
    expect(budgetSuggestions(data)).toMatchObject({ averageIncomeCents: null, goalCapCents: null });
    data.history[2]!.expenseCents = 0;
    expect(budgetSuggestions(data).options).toEqual([]);
    expect(() => budgetSuggestions({ ...data, month: '2027-02' })).toThrow();
  });
  it('keeps expired, met and unset goals out of the cap', () => {
    const data = sample();
    for (const savings of [
      null,
      { ...data.savings!, gapCents: 0 },
      { ...data.savings!, dueDay: '2027-01-01', overdue: true },
    ]) {
      expect(budgetSuggestions({ ...data, savings }).goalCapCents).toBeNull();
    }
  });
  it('can reserve the entire monthly income without reducing committed amounts', () => {
    const data = sample();
    data.savings!.dueDay = '2027-01-31';
    expect(budgetSuggestions(data)).toMatchObject({
      goalCapCents: 0,
      options: [{ totalCents: 80 }],
    });
  });
  it('uses exact averages at the safe limit and rejects invalid or overflowing facts', () => {
    const data = sample();
    const max = Number.MAX_SAFE_INTEGER;
    data.history.forEach((row, i) => {
      row.expenseCents = max - i;
    });
    expect(budgetSuggestions(data).options[0]!.referenceCents).toBe(max - 1);
    expect(() => budgetSuggestions({ ...data, usedCents: 0 })).toThrow();
    expect(() => budgetSuggestions({ ...data, categoryTotalCents: 1.1 })).toThrow();
    data.fixed.pendingCents = max;
    expect(() => budgetSuggestions(data)).toThrow();
  });
});
