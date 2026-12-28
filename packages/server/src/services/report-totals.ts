import { ValidationError } from './transaction-errors.js';

export function safeCents(value: number): number {
  if (!Number.isSafeInteger(value)) throw new ValidationError('统计金额超出安全范围，请缩小区间或选择单个账户。');
  return value;
}

export class ReportTotals {
  incomeCents = 0;
  expenseCents = 0;
  refundIncomeCents = 0;
  salaryIncomeCents = 0;

  get surplusCents(): number { return this.incomeCents - this.expenseCents; }

  add(income: number, expense: number, refund: number, salary: number) {
    this.incomeCents = safeCents(this.incomeCents + income);
    this.expenseCents = safeCents(this.expenseCents + expense);
    this.refundIncomeCents = safeCents(this.refundIncomeCents + refund);
    this.salaryIncomeCents = safeCents(this.salaryIncomeCents + salary);
  }
}
