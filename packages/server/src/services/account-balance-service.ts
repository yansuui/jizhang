/**
 * Account balances — the read side of "how much money do I have".
 *
 * The arithmetic lives in `@jizhang/shared` (`account-balance.ts`); this service only reads
 * rows and renames them to camelCase. That split is the project's standing rule: the server
 * owns rows, `shared` owns money (`spec/backend/index.md`: "The accounting rules live in
 * `@jizhang/shared`, not here. The server reads rows and hands them to pure functions").
 *
 * One consistent snapshot, no date filter — see the module comment on
 * `computeAccountBalances` for why the whole ledger counts rather than a window.
 *
 * Soft-deleted accounts are excluded from the query entirely, so their balance leaves the
 * balance sheet while their historical bills stay in the ledger. That is the documented
 * soft-delete behaviour in `database-guidelines.md` ("a soft-deleted row must disappear from
 * derived views too"); the management screen warns how much will leave the total before the
 * user confirms a delete.
 */
import {
  computeAccountBalances,
  investmentChanges,
  investmentTotals,
  loanPositions,
  computeBalanceSheet,
  type AccountAdjustmentLike,
  type AccountFlow,
  type AccountFlowTransaction,
  type SalaryReceipt,
  type TransferLike,
} from '@jizhang/shared';
import { readInvestments } from './investment-events.js';
import { readLoanMovements } from './loan-movements.js';
import { ValidationError } from './transaction-errors.js';
import type { Db } from '../db/index.js';
import { mapLedgerTransactionRow, type LedgerTransactionRow } from './ledger-row-mapping.js';

export interface AccountBalanceDto {
  readonly accountId: string;
  readonly disabled: boolean;
  readonly isBuiltin: boolean;
  readonly updatedAt: number;
  /** Sent along so a caller can render a row before master data has loaded. */
  readonly name: string;
  readonly type: number;
  readonly initialBalanceCents: number;
  readonly incomeCents: number;
  readonly expenseCents: number;
  readonly salaryCents: number;
  readonly loanPrincipalCents?: number;
  readonly investmentCashCents?: number;
  readonly adjustmentCents: number;
  /** Transfers received into this account. */
  readonly transferInCents: number;
  /** Transfers sent out of this account. */
  readonly transferOutCents: number;
  readonly balanceCents: number;
  readonly isDefaultPayment: boolean;
  readonly icon: string;
  readonly color: number;
  readonly includeInAssets: boolean;
}

export interface AccountBalancesResult {
  readonly items: AccountBalanceDto[];
  /** Valuation of included holdings. The account rows only report cash. */
  readonly investmentValueCents?: number;
  readonly missingPriceCount?: number;
  /** Outstanding principal positions are included in the totals, separate from real account items. */
  readonly receivableCents?: number;
  readonly payableCents?: number;
  /** The net: `totalAssetsCents − totalLiabilitiesCents`. May be negative. */
  readonly totalBalanceCents: number;
  /** Positive balances including receivables. */
  readonly totalAssetsCents: number;
  /** Money owed, as a positive magnitude: the sum of the negative balances, negated. */
  readonly totalLiabilitiesCents: number;
}

interface AccountRow {
  readonly id: string;
  readonly name: string;
  readonly type: number;
  readonly initial_balance_cents: number;
  readonly disabled: number;
  readonly is_builtin: number;
  readonly updated_at: number;
  readonly is_default_payment: number;
  readonly icon: string;
  readonly color: number;
  readonly include_in_assets: number;
}

interface TransactionRow extends LedgerTransactionRow {
  readonly account_id: string;
}

interface SalaryRow {
  readonly account_id: string;
  readonly amount_cents: number;
}

interface TransferRow {
  readonly from_account_id: string;
  readonly to_account_id: string;
  readonly amount_cents: number;
}

interface AdjustmentRow {
  readonly account_id: string;
  readonly adjustment_cents: number;
}

export class AccountBalanceService {
  private readonly db: Db;

  constructor(db: Db) {
    this.db = db;
  }

  /**
   * Every live account's balance, in the management screen's own order
   * (`sort_order, name`), plus the balance-sheet total.
   *
   * Combine the included account flows and the two outstanding loan positions.
   * Both come from the same read snapshot, including when used inside a write.
   */
  balances(): AccountBalancesResult {
    try {
      return this.db.transaction(() => this.snapshot())();
    } catch (error) {
      if (error instanceof RangeError) throw new ValidationError(error.message);
      throw error;
    }
  }

  private snapshot(): AccountBalancesResult {
    const accounts = this.db
      .prepare(
        `SELECT id, name, type, initial_balance_cents, disabled, is_builtin, updated_at,
                is_default_payment, icon, color, include_in_assets
           FROM accounts WHERE deleted = 0 ORDER BY sort_order, name, id`,
      )
      .all() as AccountRow[];

    const transactionRows = this.db
      .prepare(
        `SELECT id, type, amount_cents, category_id, account_id, date, is_refund
           FROM transactions
          WHERE deleted = 0`,
      )
      .all() as TransactionRow[];

    const salaryRows = this.db
      .prepare(
        'SELECT account_id, amount_cents FROM salary_records WHERE deleted = 0',
      )
      .all() as SalaryRow[];

    const transferRows = this.db
      .prepare(
        'SELECT from_account_id, to_account_id, amount_cents FROM transfers WHERE deleted = 0',
      )
      .all() as TransferRow[];

    const adjustmentRows = this.db
      .prepare(
        `SELECT account_id, adjustment_cents
           FROM account_reconciliation_adjustments
          WHERE reversed_at IS NULL`,
      )
      .all() as AdjustmentRow[];

    const transactions: AccountFlowTransaction[] = transactionRows.map((row) => ({
      ...mapLedgerTransactionRow(row),
      accountId: row.account_id,
    }));

    const salaries: SalaryReceipt[] = salaryRows.map((row) => ({
      accountId: row.account_id,
      amountCents: row.amount_cents,
    }));

    // No `date` reaches the shared function for a transfer, and that is not an omission: a
    // balance is a point-in-time stock, and neither bills nor salaries are filtered by date
    // either (see `computeAccountBalances`). Adding a window here would make the home total
    // disagree with the rows listed under it.
    const transfers: TransferLike[] = transferRows.map((row) => ({
      fromAccountId: row.from_account_id,
      toAccountId: row.to_account_id,
      amountCents: row.amount_cents,
    }));

    const adjustments: AccountAdjustmentLike[] = adjustmentRows.map((row) => ({
      accountId: row.account_id,
      amountCents: row.adjustment_cents,
    }));

    const { movements, positions } = readLoanMovements(this.db);
    const investments = readInvestments(this.db);
    const flows = computeAccountBalances({
      investmentChanges: investmentChanges(investments.items),
      loanMovements: movements,
      accounts: accounts.map((row) => ({
        id: row.id,
        initialBalanceCents: row.initial_balance_cents,
      })).concat([...positions, ...investments.holdings].map(row => ({ id: row.id, initialBalanceCents: 0 }))),
      transactions,
      salaries,
      adjustments,
      transfers,
    });

    const byId = new Map<string, AccountFlow>();
    for (const flow of flows) byId.set(flow.accountId, flow);

    const items: AccountBalanceDto[] = accounts.map((row) => {
      const flow = byId.get(row.id);
      // `computeAccountBalances` returns one flow per entry in `accounts`, in that order, so
      // this cannot be missing. Assert rather than substitute a default: an id where a name
      // belongs, or a type-5 account that is really a card, would be a silent lie on screen.
      if (flow === undefined) {
        throw new Error(`No balance was computed for account ${row.id}.`);
      }
      return {
        ...flow, name: row.name, type: row.type,
        disabled: row.disabled === 1, isBuiltin: row.is_builtin === 1, updatedAt: row.updated_at,
        isDefaultPayment: row.is_default_payment === 1,
        icon: row.icon,
        color: row.color,
        includeInAssets: row.include_in_assets === 1,
      };
    });

    // One call produces all three figures, so the net and its two parts cannot drift apart.
    const includedAccountIds = new Set(
      accounts.filter((row) => row.include_in_assets === 1).map((row) => row.id),
    );
    for (const row of positions) includedAccountIds.add(row.id);
    const visible = investments.items.filter(item => includedAccountIds.has(item.accountId));
    const included = investmentTotals(visible);
    for (const holding of investments.holdings) {
      if (includedAccountIds.has(holding.accountId)) includedAccountIds.add(holding.id);
    }
    const sheet = computeBalanceSheet(flows.filter((flow) => includedAccountIds.has(flow.accountId)));

    if ((positions.length || investments.items.length) && ![sheet.assetsCents, sheet.liabilitiesCents, sheet.netCents].every(Number.isSafeInteger)) {
      throw new ValidationError('资产合计超出安全整数范围。');
    }
    return {
      items,
      ...(visible.length > 0 && {
        investmentValueCents: included.valueCents, missingPriceCount: included.missingPriceCount,
      }),
      ...(positions.length > 0 && {
        receivableCents: byId.get(loanPositions.lend.id)?.balanceCents ?? 0,
        payableCents: Math.abs(byId.get(loanPositions.borrow.id)?.balanceCents ?? 0),
      }),
      totalBalanceCents: sheet.netCents,
      totalAssetsCents: sheet.assetsCents,
      totalLiabilitiesCents: sheet.liabilitiesCents,
    };
  }
}
