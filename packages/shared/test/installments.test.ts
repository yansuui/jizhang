import { describe, expect, it } from 'vitest';
import { computeCreditCard } from '../src/credit-card.js';
import { computeInstallment, installmentFlows } from '../src/installments.js';

const at = (day: string) => Date.parse(day + 'T00:00:00+08:00');
const card = { statementDay: 31, dueDay: 10, reminderDays: 3 };
const terms = { date: at('2028-02-01') - 1, principalCents: 10001, feeCents: 5, periods: 3 };
const now = at('2028-02-11');

describe('installments', () => {
  it('anchors each statement to the configured day including leap years and the Beijing cutoff', () => {
    const plan = computeInstallment(terms, card, [], 0, now);
    expect(plan.installments).toMatchObject([
      { statementDate: '2028-01-31', dueDate: '2028-02-10', principalCents: 3333, feeCents: 1, dueCents: 3334, status: 'overdue' },
      { statementDate: '2028-02-29', dueDate: '2028-03-10', principalCents: 3334, feeCents: 2, dueCents: 3336, status: 'open' },
      { statementDate: '2028-03-31', dueDate: '2028-04-10', principalCents: 3334, feeCents: 2, dueCents: 3336 },
    ]);
    expect(computeInstallment(terms, card, [], 0, now - 1).status).toBe('open');
    expect(computeInstallment({ ...terms, date: terms.date + 1 }, card, [], 0, now).installments[0]?.statementDate).toBe('2028-02-29');
  });
  it('conserves every cent even at the safe-integer boundary', () => {
    for (let periods = 2; periods <= 60; periods++) {
      const plan = computeInstallment({ ...terms, periods, principalCents: Number.MAX_SAFE_INTEGER - 5 }, card, [], 0, now);
      expect(plan.installments.reduce((sum, row) => sum + row.dueCents, 0)).toBe(Number.MAX_SAFE_INTEGER);
      expect(plan.installments.reduce((sum, row) => sum + row.feeCents, 0)).toBe(5);
    }
  });
  it('applies actual fees separately, refunds from the tail and waives charges on closed periods', () => {
    const paid = [{ principalCents: 3333, feeCents: 1 }];
    const partial = computeInstallment(terms, card, paid, 3335, now);
    expect(partial).toMatchObject({ remainingCents: 3333, remainingFeeCents: 2, dueCents: 3335, returnedCents: 3335 });
    expect(partial.installments).toMatchObject([{ status: 'paid' }, { returnedCents: 1 }, { status: 'returned', dueCents: 0 }]);
    expect(computeInstallment(terms, card, paid, 10001, now)).toMatchObject({
      status: 'returned', returnedCents: 6668, paidFeeCents: 1, dueCents: 0,
    });
    expect(computeInstallment(terms, card, [{ principalCents: 10001, feeCents: 3 }], 0, now))
      .toMatchObject({ status: 'settled', dueCents: 0, paidFeeCents: 3 });
  });
  it('defers billing without deferring the liability or creating future transactions', () => {
    for (const [day, due] of [['2028-01-31', 0], ['2028-02-01', 3333], ['2028-03-01', 6667], ['2028-04-01', 10001]] as const) {
      const time = Math.max(at(day), terms.date);
      expect(computeCreditCard(card, 0, installmentFlows(terms, card, time), time))
        .toMatchObject({ balanceCents: -10001, futureCount: 0, dueCents: due, unbilledCents: 10001 - due });
    }
  });
  it.each([{ periods: 1 }, { periods: 61 }, { periods: 2.5 }, { principalCents: 2 }, { feeCents: -1 },
    { principalCents: Number.MAX_SAFE_INTEGER }, { feeCents: 0.5 }, { date: NaN }])('rejects invalid terms %j', value => {
    expect(() => computeInstallment({ ...terms, ...value }, card, [], 0, now)).toThrow(RangeError);
  });
  it('rejects invalid credits and principal overpayment', () => {
    expect(() => computeInstallment(terms, card, [], -1, now)).toThrow();
    expect(() => computeInstallment(terms, card, [{ principalCents: 10002, feeCents: 0 }], 0, now)).toThrow();
  });
});
