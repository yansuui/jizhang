import { cardCycles, type CreditCardFlow, type CreditCardSettings } from './credit-card.js';

export interface InstallmentTerms {
  date: number;
  principalCents: number;
  periods: number;
  feeCents: number;
}

export interface InstallmentPayment {
  principalCents: number;
  feeCents: number;
}

function amount(value: number) {
  if (!Number.isSafeInteger(value) || value < 0) throw new RangeError('分期金额必须为非负安全整数分。');
  return value;
}

// Each of the last n periods takes one extra cent. Never round through yuan.
function share(cents: number, periods: number, index: number) {
  const remainder = cents % periods;
  return (cents - remainder) / periods + (index >= periods - remainder ? 1 : 0);
}

function schedule(terms: InstallmentTerms, settings: CreditCardSettings) {
  const { date, principalCents, periods, feeCents } = terms;
  if (!Number.isSafeInteger(date) || date < Date.UTC(2000, 0, 1) || date >= Date.UTC(9990, 0, 1) ||
      !Number.isInteger(periods) || periods < 2 || periods > 60 || amount(principalCents) < periods) {
    throw new RangeError('请核对消费日期和期数（2 至 60 期，每期本金至少 1 分）。');
  }
  amount(principalCents + amount(feeCents));
  return cardCycles(settings, date, periods).map((cycle, i) => ({
    ...cycle, number: i + 1, principalCents: share(principalCents, periods, i),
    feeCents: share(feeCents, periods, i),
  }));
}

/** Only changes when the card bills principal. The entire purchase is already
 * outstanding. Keep later parts in today's open cycle, never in future ledger rows.
 * Credits (including early payments and returns) already enter the card once. */
export function installmentFlows(terms: InstallmentTerms, settings: CreditCardSettings, now: number): CreditCardFlow[] {
  return schedule(terms, settings).map(row => ({
    date: Math.max(terms.date, Math.min(now, row.closeAt)), flowCents: -row.principalCents, kind: 'other',
  }));
}

/** User-matched principal first, then same-card returns from the last period
 * backwards. Never infer a match from the amount of an unrelated card credit. */
export function computeInstallment(
  terms: InstallmentTerms, settings: CreditCardSettings, payments: readonly InstallmentPayment[],
  refundCents: number, now: number,
) {
  const rows = schedule(terms, settings);
  let paidCents = 0;
  let paidFeeCents = 0;
  for (const payment of payments) {
    paidCents = amount(paidCents + amount(payment.principalCents));
    paidFeeCents = amount(paidFeeCents + amount(payment.feeCents));
    if (!payment.principalCents || paidCents > terms.principalCents) throw new RangeError('还款本金无效。');
  }
  amount(paidCents + paidFeeCents);
  const returnedCents = Math.min(amount(refundCents), terms.principalCents - paidCents);
  const remainingCents = terms.principalCents - paidCents - returnedCents;
  let paid = paidCents;
  let remaining = remainingCents;
  let remainingFeeCents = 0;
  const today = new Date(now + 8 * 3600000).toISOString().slice(0, 10);
  const installments = rows.map(({ number, statementDate, dueDate, principalCents, feeCents }) => {
    const applied = Math.min(paid, principalCents);
    paid -= applied;
    const left = Math.min(remaining, principalCents - applied);
    remaining -= left;
    const returned = principalCents - applied - left;
    const dueCents = left > 0 ? left + feeCents : 0;
    if (left > 0) remainingFeeCents += feeCents;
    return {
      number, statementDate, dueDate, principalCents, feeCents, paidCents: applied,
      returnedCents: returned, remainingCents: left, dueCents,
      status: left > 0 ? (dueDate < today ? 'overdue' : 'open') : returned > 0 ? 'returned' : 'paid',
    };
  });
  const next = installments.find(row => row.remainingCents > 0);
  return {
    installments, paidCents, paidFeeCents, returnedCents, remainingCents, remainingFeeCents,
    dueCents: remainingCents + remainingFeeCents, revision: payments.length,
    status: next?.status ?? (returnedCents ? 'returned' : 'settled'),
  };
}
