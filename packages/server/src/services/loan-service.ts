import { randomUUID } from 'node:crypto';
import { computeLoan, loanTotals, type LoanPayment, type LoanTerms } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { AccountBalanceService } from './account-balance-service.js';
import { requireFinancialOperationId, runFinancialOperation } from './financial-operation-store.js';
import { salaryCategoryIds } from './salary-classification.js';
import { ConflictError, NotFoundError, ValidationError } from './transaction-errors.js';
import { TransactionService } from './transaction-service.js';

interface LoanRow extends LoanTerms {
  id: string;
  counterparty: string;
  accountName: string;
}
interface PaymentRow extends LoanPayment {
  id: string;
  loanId: string;
  accountName: string;
  interestTransactionId: string | null;
}

const common = ['operationId', 'expectedUserId', 'expectedAccountUpdatedAt', 'date', 'accountId', 'principalCents'];
const openingFields = new Set([...common, 'direction', 'counterparty', 'dueDay']);
const paymentFields = new Set([...common, 'expectedRevision', 'interestCents', 'interestCategoryId']);

function validate(condition: unknown, message = '借款字段无效，请核对后重试。'): asserts condition {
  if (!condition) throw new ValidationError(message);
}
function integer(value: unknown) {
  validate(typeof value === 'number' && Number.isSafeInteger(value));
  return value;
}
function checked<T>(read: () => T): T {
  try {
    return read();
  } catch (error) {
    if (error instanceof RangeError) throw new ValidationError(error.message);
    throw error;
  }
}

export class LoanService {
  constructor(private readonly db: Db, private readonly actorId: string, private readonly now = Date.now) {}

  private records(id: string | null, now: number) {
    const loans = this.db.prepare(`
      SELECT l.id, l.direction, l.counterparty, l.account_id AS accountId, a.name AS accountName,
             l.principal_cents AS principalCents, l.date, l.due_day AS dueDay
        FROM loans l JOIN accounts a ON a.id=l.account_id
       WHERE (? IS NULL OR l.id=?) ORDER BY l.date DESC, l.id
    `).all(id, id) as LoanRow[];
    const payments = this.db.prepare(`
      SELECT r.id, r.loan_id AS loanId, r.account_id AS accountId, a.name AS accountName,
             r.principal_cents AS principalCents, r.date, r.interest_transaction_id AS interestTransactionId,
             COALESCE(t.amount_cents, 0) AS interestCents
        FROM loan_repayments r JOIN accounts a ON a.id=r.account_id
        LEFT JOIN transactions t ON t.id=r.interest_transaction_id
       WHERE (? IS NULL OR r.loan_id=?) ORDER BY r.loan_id, r.revision
    `).iterate(id, id) as Iterable<PaymentRow>;
    const byLoan = new Map<string, PaymentRow[]>();
    for (const payment of payments) {
      const group = byLoan.get(payment.loanId) ?? [];
      group.push(payment);
      byLoan.set(payment.loanId, group);
    }
    return loans.map(loan => {
      const repayments = byLoan.get(loan.id) ?? [];
      return { ...loan, repayments, ...computeLoan(loan, repayments, now) };
    });
  }

  private categories() {
    const wages = salaryCategoryIds(this.db);
    const rows = this.db.prepare(`
      SELECT c.id, c.name, c.type FROM categories c
       WHERE c.deleted=0 AND c.id <> 'builtin-income-refund'
         AND NOT EXISTS (SELECT 1 FROM categories child WHERE child.parent_id=c.id AND child.deleted=0)
       ORDER BY c.sort_order, c.name, c.id
    `).all() as { id: string; name: string; type: number }[];
    return rows.filter(row => !wages.has(row.id));
  }

  list() {
    return checked(() => this.db.transaction(() => {
      const calculatedAt = this.now();
      const items = this.records(null, calculatedAt);
      const accounts = this.db.prepare(`
        SELECT id, name, updated_at AS updatedAt FROM accounts
         WHERE deleted=0 AND disabled=0 ORDER BY is_default_payment DESC, sort_order, name, id
      `).all();
      return { userId: this.actorId, calculatedAt, accounts, categories: this.categories(), items, ...loanTotals(items) };
    })());
  }

  post(body: unknown, loanId?: string) {
    validate(body && typeof body === 'object' && !Array.isArray(body));
    const input = body as Record<string, unknown>;
    const operationId = requireFinancialOperationId(input.operationId);
    const now = this.now();
    const resource = loanId === undefined ? '/api/v1/loans' : '/api/v1/loans/' + loanId + '/repayments';
    return checked(() => runFinancialOperation(this.db, {
      operationId, actorId: this.actorId, method: 'POST', resource, canonicalPayload: input, now,
    }, () => {
      const fields = loanId === undefined ? openingFields : paymentFields;
      validate(Object.keys(input).every(key => fields.has(key)));
      const { accountId, expectedUserId } = input;
      validate(typeof accountId === 'string' && accountId.length > 0 && accountId.trim() === accountId);
      const version = integer(input.expectedAccountUpdatedAt);
      const accountVersion = this.db.prepare(
        'SELECT updated_at FROM accounts WHERE id=? AND deleted=0 AND disabled=0',
      ).pluck().get(accountId);
      if (expectedUserId !== this.actorId || version !== accountVersion) {
        throw new ConflictError('账号或账户已变化，请刷新后重新核对。');
      }
      const principal = { accountId, principalCents: integer(input.principalCents), date: integer(input.date) };
      const id = randomUUID();
      let interestTransactionId: string | null = null;
      if (loanId === undefined) {
        const { direction, counterparty, dueDay = null } = input;
        validate(direction === 'borrow' || direction === 'lend');
        validate(typeof counterparty === 'string' && counterparty.trim().length > 0 && counterparty.length <= 80);
        validate(dueDay === null || typeof dueDay === 'string');
        computeLoan({ ...principal, direction, dueDay }, [], now);
        this.db.prepare(`
          INSERT INTO loans(id,direction,counterparty,account_id,principal_cents,date,due_day) VALUES (?,?,?,?,?,?,?)
        `).run(id, direction, counterparty.trim(), accountId, principal.principalCents, principal.date, dueDay);
      } else {
        const loan = this.records(loanId, now)[0];
        if (!loan) throw new NotFoundError('未找到这笔借款。');
        if (loan.revision !== integer(input.expectedRevision) || loan.status === 'settled') {
          throw new ConflictError('归还记录已变化或已结清，请刷新核对剩余本金。');
        }
        const interestCents = integer(input.interestCents);
        const next = computeLoan(loan, [...loan.repayments, { ...principal, interestCents }], now);
        if (interestCents > 0) {
          const type = loan.direction === 'borrow' ? 0 : 1;
          const categoryId = input.interestCategoryId;
          validate(typeof categoryId === 'string' && this.categories().some(c => c.type === type && c.id === categoryId),
            '请选择同方向的普通末级利息分类。');
          interestTransactionId = new TransactionService(this.db, { now: () => now, actorId: this.actorId }).create({
            accountId, date: principal.date, amountCents: interestCents, type, categoryId,
            note: type === 0 ? '借入利息' : '借出利息',
          }).id;
        } else {
          validate(input.interestCategoryId === undefined);
        }
        this.db.prepare(`
          INSERT INTO loan_repayments(id,loan_id,revision,account_id,principal_cents,date,interest_transaction_id)
          VALUES (?,?,?,?,?,?,?)
        `).run(id, loanId, next.revision, accountId, principal.principalCents, principal.date, interestTransactionId);
      }
      // Reject an unsafe aggregate before any event, interest bill or receipt commits.
      new AccountBalanceService(this.db).balances();
      return { statusCode: 201, response: { loanId: loanId ?? id, entryId: id, interestTransactionId, request: input } };
    }).response);
  }
}
