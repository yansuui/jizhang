import { describe, expect, it } from 'vitest';
import { computeAccountBalances, computeLoan, loanMovement, loanPositions, loanTotals } from '../src/index.js';

const date = Date.parse('2024-02-28T16:00:00Z');
const terms = { direction: 'borrow' as const, accountId: 'cash', principalCents: 10000, date, dueDay: '2024-02-29' };
const payment = { accountId: 'cash', principalCents: 3000, interestCents: 1, date };
const tomorrow = date + 86400000;

describe('loan principal and interest', () => {
  it('uses Beijing midnight after the entire due day and allows no deadline', () => {
    expect(computeLoan(terms, [], tomorrow - 1).status).toBe('open');
    expect(computeLoan(terms, [], tomorrow).status).toBe('overdue');
    expect(computeLoan({ ...terms, dueDay: null }, [], tomorrow).status).toBe('open');
  });
  it('includes interest-only events in the revision and settles exactly', () => {
    const payments = [{ ...payment, principalCents: 0 }, payment, { ...payment, principalCents: 7000 }];
    expect(computeLoan(terms, payments, tomorrow)).toEqual({
      revision: 3, repaidCents: 10000, remainingCents: 0, interestCents: 3, status: 'settled',
    });
    expect(() => computeLoan(terms, [...payments, payments[0]!], tomorrow)).toThrow();
  });
  it.each(['2024-02-28', '2024-02-30', '2024-02-031', '2025-02-29'])('rejects invalid due day %s', dueDay => {
    expect(() => computeLoan({ ...terms, dueDay }, [], tomorrow)).toThrow();
  });
  it.each([{ principalCents: 10001 }, { principalCents: -1 }, { interestCents: 1.5 },
    { principalCents: 0, interestCents: 0 }, { date: date - 1 }, { date: tomorrow + 1 },
    { interestCents: Number.MAX_SAFE_INTEGER }])('rejects invalid payment %j', invalid => {
    expect(() => computeLoan(terms, [{ ...payment, ...invalid }], tomorrow)).toThrow();
  });
  it('rejects backdating after a prior repayment and unsafe totals', () => {
    expect(() => computeLoan(terms, [{ ...payment, date: tomorrow }, payment], tomorrow)).toThrow();
    expect(() => loanTotals([1, Number.MAX_SAFE_INTEGER].map(remainingCents => ({ direction: 'lend', remainingCents })))).toThrow();
  });
  it('keeps intermediate cents exact when lending offsets a large opening and receipt', () => {
    const flows = computeAccountBalances({
      accounts: [{ id: 'cash', initialBalanceCents: Number.MAX_SAFE_INTEGER }],
      transactions: [], salaries: [{ accountId: 'cash', amountCents: 2 }],
      loanMovements: [loanMovement({ ...terms, direction: 'lend', principalCents: 2 }, false)],
    });
    expect(flows[0]?.balanceCents).toBe(Number.MAX_SAFE_INTEGER);
  });
  it.each(['borrow', 'lend'] as const)('offsets both sides of %s without recording transfer turnover', direction => {
    const sign = direction === 'borrow' ? 1 : -1;
    const flows = computeAccountBalances({
      accounts: [terms.accountId, loanPositions[direction].id].map(id => ({ id, initialBalanceCents: 0 })),
      transactions: [], salaries: [], loanMovements: [
        loanMovement({ ...terms, direction }, false), loanMovement({ ...payment, direction }, true),
      ],
    });
    expect(flows[0]).toMatchObject({ balanceCents: 7000 * sign, transferInCents: 0, transferOutCents: 0 });
    expect(flows[1]?.balanceCents).toBe(-7000 * sign);
  });
});
