import { randomUUID } from 'node:crypto';
import type { Db } from '../db/index.js';
import { AccountBalanceService } from './account-balance-service.js';
import { ConflictError, NotFoundError, ValidationError } from './transaction-service.js';

export interface AccountReconciliationAdjustmentDto {
  readonly id: string;
  readonly accountId: string;
  readonly bookBalanceCents: number;
  readonly actualBalanceCents: number;
  readonly adjustmentCents: number;
  readonly reason: string;
  readonly recordedAt: number;
  readonly reversedAt: number | null;
  readonly reversalReason: string | null;
  readonly updatedAt: number;
}

export interface AccountReconciliationResult {
  readonly accountId: string;
  readonly currentBalanceCents: number;
  readonly accountUpdatedAt: number;
  readonly items: AccountReconciliationAdjustmentDto[];
}

interface AccountRow {
  readonly updated_at: number;
  readonly deleted: number;
}

interface AdjustmentRow {
  readonly id: string;
  readonly account_id: string;
  readonly book_balance_cents: number;
  readonly actual_balance_cents: number;
  readonly adjustment_cents: number;
  readonly reason: string;
  readonly recorded_at: number;
  readonly reversed_at: number | null;
  readonly reversal_reason: string | null;
  readonly updated_at: number;
}

function mapAdjustment(row: AdjustmentRow): AccountReconciliationAdjustmentDto {
  return {
    id: row.id,
    accountId: row.account_id,
    bookBalanceCents: row.book_balance_cents,
    actualBalanceCents: row.actual_balance_cents,
    adjustmentCents: row.adjustment_cents,
    reason: row.reason,
    recordedAt: row.recorded_at,
    reversedAt: row.reversed_at,
    reversalReason: row.reversal_reason,
    updatedAt: row.updated_at,
  };
}

function safeCents(value: unknown, field: string): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value)) {
    throw new ValidationError(`${field} must be a safe integer number of cents.`);
  }
  return value;
}

function reasonText(value: unknown, field = 'reason'): string {
  if (typeof value !== 'string') throw new ValidationError(`${field} is required.`);
  const reason = value.trim();
  if (reason.length === 0 || reason.length > 200) throw new ValidationError(`${field} must be between 1 and 200 characters.`);
  return reason;
}

export class AccountReconciliationService {
  private readonly db: Db;
  private readonly now: () => number;
  private readonly balances: AccountBalanceService;

  constructor(db: Db, options: { now?: () => number } = {}) {
    this.db = db;
    this.now = options.now ?? (() => Date.now());
    this.balances = new AccountBalanceService(db);
  }

  private account(id: string): AccountRow {
    const row = this.db.prepare(
      'SELECT updated_at, deleted FROM accounts WHERE id = ?',
    ).get(id) as AccountRow | undefined;
    if (row === undefined || row.deleted !== 0) throw new NotFoundError('Account not found.');
    return row;
  }

  private expectedVersion(current: number, value: unknown): void {
    if (!Number.isSafeInteger(value)) throw new ValidationError('expectedUpdatedAt is required.');
    if (current !== value) throw new ConflictError('账户已变化，请刷新后重新核对。');
  }

  private currentBalance(accountId: string): number {
    const item = this.balances.balances().items.find((entry) => entry.accountId === accountId);
    if (item === undefined) throw new NotFoundError('Account not found.');
    return item.balanceCents;
  }

  list(accountId: string): AccountReconciliationResult {
    const account = this.account(accountId);
    const rows = this.db.prepare(
      `SELECT id, account_id, book_balance_cents, actual_balance_cents, adjustment_cents,
              reason, recorded_at, reversed_at, reversal_reason, updated_at
         FROM account_reconciliation_adjustments
        WHERE account_id = ?
        ORDER BY recorded_at DESC, id DESC`,
    ).all(accountId) as AdjustmentRow[];
    return {
      accountId,
      currentBalanceCents: this.currentBalance(accountId),
      accountUpdatedAt: account.updated_at,
      items: rows.map(mapAdjustment),
    };
  }

  create(accountId: string, input: {
    readonly actualBalanceCents?: unknown;
    readonly reason?: unknown;
    readonly expectedBalanceCents?: unknown;
    readonly expectedUpdatedAt?: unknown;
    readonly recordedAt?: unknown;
  }): AccountReconciliationAdjustmentDto {
    const actual = safeCents(input.actualBalanceCents, 'actualBalanceCents');
    const reason = reasonText(input.reason);
    const expectedBalance = safeCents(input.expectedBalanceCents, 'expectedBalanceCents');
    const recordedAt = input.recordedAt === undefined ? this.now() : safeCents(input.recordedAt, 'recordedAt');

    return this.db.transaction(() => {
      const account = this.account(accountId);
      this.expectedVersion(account.updated_at, input.expectedUpdatedAt);
      const book = this.currentBalance(accountId);
      if (book !== expectedBalance) throw new ConflictError('账户余额已变化，请刷新后重新核对。');
      const adjustmentBigInt = BigInt(actual) - BigInt(book);
      if (adjustmentBigInt > BigInt(Number.MAX_SAFE_INTEGER) || adjustmentBigInt < BigInt(Number.MIN_SAFE_INTEGER)) {
        throw new ValidationError('The reconciliation difference is outside the safe integer range.');
      }
      const adjustment = Number(adjustmentBigInt);
      const id = randomUUID();
      const at = this.now();
      this.db.prepare(
        `INSERT INTO account_reconciliation_adjustments
           (id, account_id, book_balance_cents, actual_balance_cents, adjustment_cents,
            reason, recorded_at, reversed_at, reversal_reason, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, NULL, NULL, ?)`,
      ).run(id, accountId, book, actual, adjustment, reason, recordedAt, at);
      this.db.prepare('UPDATE accounts SET updated_at = ? WHERE id = ?').run(Math.max(at, account.updated_at + 1), accountId);
      return mapAdjustment(this.db.prepare(
        `SELECT id, account_id, book_balance_cents, actual_balance_cents, adjustment_cents,
                reason, recorded_at, reversed_at, reversal_reason, updated_at
           FROM account_reconciliation_adjustments WHERE id = ?`,
      ).get(id) as AdjustmentRow);
    }).immediate();
  }

  reverse(accountId: string, adjustmentId: string, input: {
    readonly expectedBalanceCents?: unknown;
    readonly expectedUpdatedAt?: unknown;
    readonly reason?: unknown;
  }): AccountReconciliationAdjustmentDto {
    const expectedBalance = safeCents(input.expectedBalanceCents, 'expectedBalanceCents');
    const reversalReason = input.reason === undefined ? '用户撤销对账调整' : reasonText(input.reason, 'reversalReason');
    return this.db.transaction(() => {
      const account = this.account(accountId);
      this.expectedVersion(account.updated_at, input.expectedUpdatedAt);
      if (this.currentBalance(accountId) !== expectedBalance) {
        throw new ConflictError('账户余额已变化，请刷新后重新核对。');
      }
      const row = this.db.prepare(
        `SELECT id, account_id, book_balance_cents, actual_balance_cents, adjustment_cents,
                reason, recorded_at, reversed_at, reversal_reason, updated_at
           FROM account_reconciliation_adjustments
          WHERE id = ? AND account_id = ?`,
      ).get(adjustmentId, accountId) as AdjustmentRow | undefined;
      if (row === undefined) throw new NotFoundError('Reconciliation adjustment not found.');
      if (row.reversed_at !== null) throw new ConflictError('该对账调整已经撤销。');
      const at = this.now();
      this.db.prepare(
        `UPDATE account_reconciliation_adjustments
            SET reversed_at = ?, reversal_reason = ?, updated_at = ?
          WHERE id = ? AND account_id = ? AND reversed_at IS NULL`,
      ).run(at, reversalReason, at, adjustmentId, accountId);
      this.db.prepare('UPDATE accounts SET updated_at = ? WHERE id = ?').run(Math.max(at, account.updated_at + 1), accountId);
      return mapAdjustment(this.db.prepare(
        `SELECT id, account_id, book_balance_cents, actual_balance_cents, adjustment_cents,
                reason, recorded_at, reversed_at, reversal_reason, updated_at
           FROM account_reconciliation_adjustments WHERE id = ?`,
      ).get(adjustmentId) as AdjustmentRow);
    }).immediate();
  }
}
