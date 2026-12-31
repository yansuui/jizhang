import { randomUUID } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import {
  ACCOUNT_TYPE_CREDIT_CARD, computeInstallment, isCreditCardSettings,
  type CreditCardSettings, type InstallmentPayment, type InstallmentTerms,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { AccountBalanceService } from './account-balance-service.js';
import { requireFinancialOperationId, runFinancialOperation } from './financial-operation-store.js';
import { ConflictError, NotFoundError, ValidationError } from './transaction-errors.js';
import { readExpenseRefunds } from './transaction-refunds.js';
import { TransactionService } from './transaction-service.js';

interface PlanRow extends InstallmentTerms {
  id: string;
  purchaseId: string;
  accountId: string;
  accountName: string;
  note: string;
  disabled: number;
  accountUpdatedAt: number;
  config: string;
}

interface PaymentRow extends InstallmentPayment {
  planId: string;
  revision: number;
  date: number;
  transferId: string;
  fromAccountName: string;
  feeTransactionId: string | null;
}

interface Source {
  id: string;
  date: number;
  note: string;
  accountId: string;
  accountName: string;
  accountUpdatedAt: number;
  originId: string;
  originName: string;
  updatedAt: number;
  amountCents: number;
  availableCents: number;
  cardRevision: number;
}

function validate(condition: unknown): asserts condition {
  if (!condition) throw new ValidationError('请核对分期原单、期数、本金和费用。');
}
function integer(value: unknown) {
  validate(typeof value === 'number' && Number.isSafeInteger(value) && value >= 0);
  return value;
}
function checked<T>(body: () => T) {
  try {
    return body();
  } catch (error) {
    if (error instanceof RangeError) throw new ValidationError(error.message);
    throw error;
  }
}
function config(value: string): CreditCardSettings {
  const { settings } = JSON.parse(value) as { settings: unknown };
  validate(isCreditCardSettings(settings));
  return settings;
}
const base = ['operationId', 'expectedUserId'];
const actionFields = [...base, 'action', 'expectedRevision', 'expectedRefundCents'];
const pageSize = 50;

export class InstallmentService {
  constructor(private readonly db: Db, private readonly actorId: string, private readonly now = Date.now) {}

  private plans(now: number, id: string | null = null) {
    const rows = this.db.prepare(`
      SELECT p.id, t.id AS purchaseId, t.date, t.amount_cents AS principalCents, t.note,
        a.id AS accountId, a.name AS accountName, a.updated_at AS accountUpdatedAt, a.disabled, s.value_json AS config,
        p.periods, p.fee_cents AS feeCents
      FROM installment_plans p JOIN transactions t ON t.id=p.purchase_id
      JOIN accounts a ON a.id=t.account_id JOIN settings s ON s.key='credit-card:' || a.id
      WHERE (? IS NULL OR p.id=?) ORDER BY p.created_at DESC, p.id
    `).all(id, id) as PlanRow[];
    const payments = this.db.prepare(`
      SELECT m.plan_id AS planId, m.revision, r.id AS transferId, r.date, origin.name AS fromAccountName,
        m.principal_cents AS principalCents, m.fee_transaction_id AS feeTransactionId, COALESCE(f.amount_cents,0) AS feeCents
      FROM installment_payments m JOIN transfers r ON r.id=m.transfer_id
      JOIN accounts origin ON origin.id=r.from_account_id
      LEFT JOIN transactions f ON f.id=m.fee_transaction_id
      WHERE (? IS NULL OR m.plan_id=?) ORDER BY m.plan_id, m.revision
    `).iterate(id, id) as Iterable<PaymentRow>;
    const groups = new Map<string, PaymentRow[]>();
    for (const payment of payments) {
      const group = groups.get(payment.planId) ?? [];
      group.push(payment);
      groups.set(payment.planId, group);
    }
    const refunds = readExpenseRefunds(this.db, rows.map(row => row.purchaseId), false, now);
    return rows.map(({ config: value, disabled, ...row }) => {
      const matches = groups.get(row.id) ?? [];
      const refund = refunds.get(row.purchaseId);
      const refundCents = refund?.sameAccountCents ?? 0;
      return { ...row, disabled: !!disabled, payments: matches, refundCents, excludedRefund: refund?.excludedRefund ?? false,
        ...computeInstallment(row, config(value), matches, refundCents, now) };
    });
  }

  private categories() {
    return this.db.prepare(`SELECT c.id, c.name FROM categories c WHERE c.type=0 AND c.deleted=0
      AND NOT EXISTS (SELECT 1 FROM categories k WHERE k.parent_id=c.id AND k.deleted=0)
      ORDER BY c.sort_order, c.name, c.id`).all() as { id: string; name: string }[];
  }

  list() {
    return checked(() => this.db.transaction(() => {
      const calculatedAt = this.now();
      return { userId: this.actorId, calculatedAt, categories: this.categories(), items: this.plans(calculatedAt) };
    })());
  }

  private plan(id: string, now: number) {
    const plan = this.plans(now, id)[0];
    if (!plan) throw new NotFoundError('找不到这笔分期。');
    return plan;
  }

  // Always resolve the exact same snapshot inside the write transaction. Only an
  // existing transfer to the right card can be used, up to its unassigned amount.
  private sources(now: number, plan?: Pick<PlanRow, 'accountId' | 'date'>, offset = 0, id: string | null = null) {
    const join = plan
      ? 'transfers r JOIN accounts a ON a.id=r.to_account_id JOIN accounts origin ON origin.id=r.from_account_id'
      : 'transactions r JOIN accounts a ON a.id=r.account_id JOIN categories origin ON origin.id=r.category_id';
    const available = plan ? `r.amount_cents - COALESCE((
        SELECT SUM(m.principal_cents + COALESCE(f.amount_cents,0)) FROM installment_payments m
        LEFT JOIN transactions f ON f.id=m.fee_transaction_id WHERE m.transfer_id=r.id
      ),0)` : 'r.amount_cents';
    const scope = plan ? 'a.id=@account AND r.date>=@date' : `r.type=0 AND r.is_refund=0
      AND NOT EXISTS (SELECT 1 FROM loan_repayments WHERE interest_transaction_id=r.id)
      AND NOT EXISTS (SELECT 1 FROM installment_bills WHERE bill_id=r.id)`;
    return this.db.prepare(`
      SELECT r.id, r.date, r.note, r.updated_at AS updatedAt, r.amount_cents AS amountCents,
        origin.id AS originId, origin.name AS originName,
        ${available} AS availableCents, a.id AS accountId, a.name AS accountName, a.updated_at AS accountUpdatedAt,
        json_extract(s.value_json,'$.revision') AS cardRevision
      FROM ${join} JOIN settings s ON s.key='credit-card:' || a.id
      WHERE a.type=@type AND a.deleted=0 AND a.disabled=0 AND r.deleted=0 AND r.date<=@now
        AND (@id IS NULL OR r.id=@id) AND ${scope} AND availableCents>0
      ORDER BY r.date DESC, r.id LIMIT @limit OFFSET @offset
    `).all({ type: ACCOUNT_TYPE_CREDIT_CARD, now, id, limit: pageSize + 1, offset,
      ...(plan ? { account: plan.accountId, date: plan.date } : {}) }) as Source[];
  }

  options(query: Record<string, unknown>) {
    const { planId, offset = '0' } = query;
    validate(Object.keys(query).every(key => key === 'offset' || key === 'planId'));
    validate(typeof offset === 'string' && /^(0|[1-9]\d{0,8})$/.test(offset));
    validate(planId === undefined || (typeof planId === 'string' && planId.length > 0));
    return checked(() => this.db.transaction(() => {
      const now = this.now();
      const plan = planId === undefined ? undefined : this.plan(planId, now);
      const items = this.sources(now, plan, Number(offset));
      return { userId: this.actorId, planId: planId ?? null, offset: Number(offset),
        hasMore: items.length > pageSize, items: items.slice(0, pageSize) };
    })());
  }

  private source(snapshot: unknown, now: number, plan?: Pick<PlanRow, 'accountId' | 'date'>) {
    validate(snapshot && typeof snapshot === 'object' && 'id' in snapshot && typeof snapshot.id === 'string');
    const row = this.sources(now, plan, 0, snapshot.id)[0];
    if (!row || !isDeepStrictEqual(row, snapshot)) throw new ConflictError('账户、账期或原记录已变化，请刷新核对。');
    return row;
  }

  post(body: unknown, planId?: string) {
    validate(body && typeof body === 'object' && !Array.isArray(body));
    const input = body as Record<string, unknown>;
    const operationId = requireFinancialOperationId(input.operationId);
    const now = this.now();
    const resource = planId === undefined ? '/api/v1/installments' : '/api/v1/installments/' + planId + '/actions';
    return checked(() => runFinancialOperation(this.db, {
      operationId, actorId: this.actorId, method: 'POST', resource, canonicalPayload: input, now,
    }, () => {
      if (input.expectedUserId !== this.actorId) throw new ConflictError('登录账号已变化。');
      const id = planId ?? randomUUID();
      const fields = (keys: string[]) => validate(Object.keys(input).every(key => keys.includes(key)));
      let feeTransactionId: string | null = null;
      if (planId === undefined) {
        fields([...base, 'periods', 'feeCents', 'source']);
        const source = this.source(input.source, now);
        const periods = integer(input.periods);
        const fee = integer(input.feeCents);
        validate(periods >= 2 && periods <= 60);
        this.db.prepare(`INSERT INTO installment_plans(id,purchase_id,periods,fee_cents,created_at)
                         VALUES (?,?,?,?,?)`).run(id, source.id, periods, fee, now);
        // Validate the schedule against current settings and actual refunds before commit.
        this.plan(id, now);
      } else {
        const plan = this.plan(id, now);
        if (integer(input.expectedRevision) !== plan.revision || integer(input.expectedRefundCents) !== plan.refundCents) {
          throw new ConflictError('分期还款或退款已变化，请刷新。');
        }
        if (input.action === 'cancel') {
          fields(actionFields);
          // Only the schedule and its matches are removed. All actual ledger rows survive.
          this.db.prepare('DELETE FROM installment_plans WHERE id=?').run(id);
        } else {
          fields([...actionFields, 'source', 'principalCents', 'feeCents', 'feeCategoryId']);
          validate(input.action === 'pay' || input.action === 'settle');
          const principal = integer(input.principalCents);
          const fee = integer(input.feeCents);
          const next = plan.installments.find(row => row.remainingCents > 0);
          if (!next || principal !== (input.action === 'settle' ? plan.remainingCents : next.remainingCents)) {
            throw new ConflictError('请重新核对分期剩余本金。');
          }
          const source = this.source(input.source, now, plan);
          validate(integer(principal + fee) <= integer(source.availableCents));
          if (fee > 0) {
            const categoryId = input.feeCategoryId;
            validate(typeof categoryId === 'string' && this.categories().some(category => category.id === categoryId));
            feeTransactionId = new TransactionService(this.db, { actorId: this.actorId, now: () => now }).create({
              type: 0, accountId: plan.accountId, date: source.date, amountCents: fee, categoryId, note: '分期费用',
            }).id;
          } else {
            validate(input.feeCategoryId === undefined);
          }
          this.db.prepare(`INSERT INTO installment_payments(plan_id,revision,transfer_id,principal_cents,fee_transaction_id)
                           VALUES (?,?,?,?,?)`).run(id, plan.revision + 1, source.id, principal, feeTransactionId);
          this.plan(id, now);
          new AccountBalanceService(this.db).balances();
        }
      }
      return { statusCode: 201, response: { planId: id, feeTransactionId, request: input } };
    }).response);
  }
}
