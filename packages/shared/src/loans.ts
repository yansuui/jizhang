import { netAssetCents } from './net-asset-history.js';

export type LoanDirection = 'borrow' | 'lend';
export interface LoanPrincipal {
  accountId: string;
  date: number;
  principalCents: number;
}

export interface LoanTerms extends LoanPrincipal {
  direction: LoanDirection;
  dueDay: string | null;
}

export interface LoanPayment extends LoanPrincipal {
  interestCents: number;
}

// Read-only counterparts. These are never stored in accounts or offered for payment.
export const loanPositions = {
  borrow: { id: 'loan:payable', name: '借入待还' },
  lend: { id: 'loan:receivable', name: '借出待收' },
} as const;

function check(condition: boolean, message: string) {
  if (!condition) throw new RangeError(message);
}

function beijingDay(date: number) {
  return new Date(date + 8 * 3600000).toISOString().slice(0, 10);
}

function validDate(date: number, now: number) {
  return Number.isSafeInteger(date) && date >= Date.UTC(2000, 0, 1) && date <= now;
}

function validCents(value: number) {
  return Number.isSafeInteger(value) && value >= 0;
}

/** Replay in posting order. A revision is the number of immutable payment events.
 * Interest can be paid separately but never changes outstanding principal.
 */
export function computeLoan(loan: LoanTerms, payments: readonly LoanPayment[], now: number) {
  const { dueDay, date, principalCents } = loan;
  check(loan.direction === 'borrow' || loan.direction === 'lend', '请选择借入或借出。');
  check(validCents(principalCents) && principalCents > 0, '本金必须是正整数分。');
  check(validDate(date, now), '借款时间无效或晚于当前时间。');
  if (dueDay !== null) {
    const instant = Date.parse(dueDay + 'T00:00:00Z');
    check(/^\d{4}-\d{2}-\d{2}$/.test(dueDay) && Number.isFinite(instant) &&
      new Date(instant).toISOString().slice(0, 10) === dueDay && dueDay >= beijingDay(date),
    '到期日无效或早于借款日。');
  }
  let remainingCents = principalCents;
  let interestCents = 0;
  let lastDate = date;
  for (const payment of payments) {
    check(validDate(payment.date, now) && payment.date >= lastDate, '归还时间不能早于前一笔或晚于当前时间。');
    check(remainingCents > 0 && validCents(payment.principalCents) && payment.principalCents <= remainingCents,
      '归还本金超过剩余本金或已经结清。');
    check(validCents(payment.interestCents) && payment.principalCents + payment.interestCents > 0,
      '请输入归还本金或利息。');
    netAssetCents(BigInt(payment.principalCents) + BigInt(payment.interestCents));
    interestCents = netAssetCents(BigInt(interestCents) + BigInt(payment.interestCents));
    remainingCents -= payment.principalCents;
    lastDate = payment.date;
  }
  return {
    revision: payments.length, remainingCents, interestCents, repaidCents: principalCents - remainingCents,
    status: remainingCents === 0 ? 'settled' : dueDay !== null && dueDay < beijingDay(now) ? 'overdue' : 'open',
  };
}

/** Both legs of principal move together. Only the associated interest bill affects income/expense. */
export function loanMovement(row: LoanPrincipal & { direction: LoanDirection }, repayment: boolean) {
  const position = loanPositions[row.direction].id;
  const received = (row.direction === 'borrow') !== repayment;
  return {
    fromAccountId: received ? position : row.accountId,
    toAccountId: received ? row.accountId : position,
    amountCents: row.principalCents,
    date: row.date,
  };
}

export function loanTotals(rows: readonly { direction: LoanDirection; remainingCents: number }[]) {
  let receivable = 0n;
  let payable = 0n;
  for (const row of rows) {
    if (row.direction === 'borrow') payable += BigInt(row.remainingCents);
    else receivable += BigInt(row.remainingCents);
  }
  return { receivableCents: netAssetCents(receivable), payableCents: netAssetCents(payable) };
}
