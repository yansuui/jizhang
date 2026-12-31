import {
  ACCOUNT_TYPE_CREDIT_CARD, computeCreditCard, installmentFlows, isCreditCardSettings, ledgerFlowCents, transferFlowCents,
  type CreditCardFlow, type CreditCardSettings,
} from '@jizhang/shared';
import { readLoanMovements } from './loan-movements.js';
import type { Db } from '../db/index.js';
import { mapLedgerTransactionRow, type LedgerTransactionRow } from './ledger-row-mapping.js';
import { ConflictError, NotFoundError, ValidationError } from './transaction-errors.js';

const key = 'credit-card:';
const allowed = new Set(['statementDay', 'dueDay', 'reminderDays', 'expectedRevision', 'expectedUpdatedAt']);

interface CardRow {
  id: string;
  name: string;
  disabled: number;
  updated_at: number;
  initial_balance_cents: number;
  value_json: string | null;
}

function preferences(row: CardRow) {
  if (row.value_json === null) return { revision: 0, settings: null };
  const data = JSON.parse(row.value_json) as { revision: number; settings: CreditCardSettings };
  if (!data || !Number.isSafeInteger(data.revision) || data.revision < 1 || !isCreditCardSettings(data.settings)) {
    throw new ValidationError('信用卡设置无效，请核对账本。');
  }
  return data;
}

/** Read original facts once per table, including both sides of card-to-card transfers.
 * Refund links and allocations are intentionally absent. Only the receiving account is credited.
 */
function readFlows(db: Db, cards: Map<string, CreditCardSettings>, now: number) {
  const ids = [...cards.keys()];
  const groups = new Map(ids.map(id => [id, [] as CreditCardFlow[]]));
  if (ids.length === 0) return groups;
  const scope = JSON.stringify(ids);
  const transactions = db.prepare(`
    SELECT t.id, t.type, t.amount_cents, t.category_id, t.account_id, t.date, t.is_refund, p.periods, p.fee_cents
    FROM transactions t LEFT JOIN installment_plans p ON p.purchase_id=t.id
    WHERE t.deleted = 0 AND t.account_id IN (SELECT value FROM json_each(?))
  `).iterate(scope) as Iterable<LedgerTransactionRow & { account_id: string; periods: number | null; fee_cents: number }>;
  for (const row of transactions) {
    if (row.periods !== null) {
      groups.get(row.account_id)!.push(...installmentFlows({
        date: row.date, principalCents: row.amount_cents, periods: row.periods, feeCents: row.fee_cents,
      }, cards.get(row.account_id)!, now));
      continue;
    }
    const txn = { ...mapLedgerTransactionRow(row), accountId: row.account_id };
    groups.get(row.account_id)!.push({
      date: txn.date, flowCents: ledgerFlowCents(txn), kind: txn.isRefund ? 'refund' : 'other',
    });
  }
  const transfers = db.prepare(`
    SELECT from_account_id AS fromAccountId, to_account_id AS toAccountId, date, amount_cents AS amountCents
    FROM transfers WHERE deleted = 0 AND (from_account_id IN (SELECT value FROM json_each(?))
      OR to_account_id IN (SELECT value FROM json_each(?)))
  `).iterate(scope, scope) as Iterable<{ fromAccountId: string; toAccountId: string; date: number; amountCents: number }>;
  for (const row of transfers) {
    for (const id of [row.fromAccountId, row.toAccountId]) {
      groups.get(id)?.push({ date: row.date, flowCents: transferFlowCents(row, id), kind: 'transfer' });
    }
  }
  for (const row of readLoanMovements(db).movements) {
    for (const id of [row.fromAccountId, row.toAccountId]) {
      groups.get(id)?.push({ date: row.date, flowCents: transferFlowCents(row, id), kind: 'other' });
    }
  }
  // Reversed adjustments disappear from the current ledger, just as in /accounts/balances.
  const others = db.prepare(`
    SELECT account_id, date, amount_cents AS amount FROM salary_records
      WHERE deleted = 0 AND account_id IN (SELECT value FROM json_each(?))
    UNION ALL
    SELECT account_id, recorded_at, adjustment_cents FROM account_reconciliation_adjustments
      WHERE reversed_at IS NULL AND account_id IN (SELECT value FROM json_each(?))
  `).iterate(scope, scope) as Iterable<{ account_id: string; date: number; amount: number }>;
  for (const row of others) {
    groups.get(row.account_id)!.push({ date: row.date, flowCents: row.amount, kind: 'other' });
  }
  return groups;
}

export class CreditCardService {
  private readonly now: () => number;
  constructor(private readonly db: Db, options: { now?: (() => number) | undefined } = {}) {
    this.now = options.now ?? Date.now;
  }

  private cards(id?: string) {
    const rows = this.db.prepare(`
      SELECT a.id, a.name, a.disabled, a.updated_at, a.initial_balance_cents, s.value_json
      FROM accounts a LEFT JOIN settings s ON s.key = ? || a.id
      WHERE a.type = ? AND a.deleted = 0 AND (? IS NULL OR a.id = ?)
      ORDER BY a.sort_order, a.name, a.id
    `).all(key, ACCOUNT_TYPE_CREDIT_CARD, id ?? null, id ?? null) as CardRow[];
    if (id !== undefined && !rows.length) throw new NotFoundError('信用卡账户不存在或类型已更改。');
    return rows;
  }

  private snapshot(rows: CardRow[], now: number) {
    const configured = rows.map(row => ({ ...row, ...preferences(row) }));
    const cards = new Map<string, CreditCardSettings>();
    for (const row of configured) if (row.settings) cards.set(row.id, row.settings);
    const flows = readFlows(this.db, cards, now);
    const items = configured.map(row => {
      const { revision, settings } = row;
      const disabled = row.disabled === 1;
      try {
        const summary = settings && computeCreditCard(settings, row.initial_balance_cents, flows.get(row.id)!, now);
        if (disabled && summary) summary.reminder = null;
        return { accountId: row.id, name: row.name, updatedAt: row.updated_at, disabled, revision, settings, summary };
      } catch (error) {
        if (error instanceof RangeError) throw new ValidationError(error.message);
        throw error;
      }
    });
    return { calculatedAt: now, timeZone: 'Asia/Shanghai', items };
  }

  list(query: Record<string, unknown>) {
    const id = query.accountId;
    if (Object.keys(query).some(field => field !== 'accountId') ||
        (id !== undefined && (typeof id !== 'string' || !id || id.trim() !== id || id.length > 128))) {
      throw new ValidationError('请提供单个完整的信用卡账户编号。');
    }
    return this.db.transaction(() => this.snapshot(this.cards(id), this.now()))();
  }

  save(id: string, input: Record<string, unknown>) {
    const { expectedRevision, expectedUpdatedAt, ...settings } = input;
    if (Object.keys(input).some(field => !allowed.has(field)) || !isCreditCardSettings(settings)
      || typeof expectedRevision !== 'number' || !Number.isSafeInteger(expectedRevision) || expectedRevision < 0
      || !Number.isSafeInteger(expectedRevision + 1) || !Number.isSafeInteger(expectedUpdatedAt)) {
      throw new ValidationError('请核对账户版本、账单日和还款日（1 至 31）、提醒天数（0 至 14 或 null）。');
    }
    return this.db.transaction(() => {
      const row = this.cards(id)[0]!;
      if (row.disabled || row.updated_at !== expectedUpdatedAt || preferences(row).revision !== expectedRevision) {
        throw new ConflictError('账户或账期已变化，请刷新后重新核对。');
      }
      const now = this.now();
      this.db.prepare(`
        INSERT INTO settings (key, value_json, updated_at) VALUES (?, ?, ?)
        ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at
      `).run(key + id, JSON.stringify({ revision: expectedRevision + 1, settings }), now);
      return this.snapshot(this.cards(id), now).items[0]!;
    }).immediate();
  }
}
