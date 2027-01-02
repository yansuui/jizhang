import {
  currencyAccountFlows,
  currencyBalanceSheet,
  currencyMoney,
  investmentChanges,
  type Currency,
  type CurrencyPosting,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { readInvestments } from './investment-events.js';
import { readLoanMovements } from './loan-movements.js';

type Opening = {
  id: string;
  currency: Currency;
  initial_balance_minor: number;
  deleted: number;
  include_in_assets: number;
};

/** Salary rows and ordinary income remain distinct. Do not join refund links or allocations. */
function* cashPostings(db: Db): Generator<CurrencyPosting> {
  const singles = db
    .prepare(
      `
    SELECT CASE WHEN type=0 THEN 'expense' WHEN type=1 THEN 'income' END AS kind,
           account_id AS accountId, currency, amount_minor AS minor
      FROM currency_transactions WHERE deleted=0
    UNION ALL
    SELECT 'salary', account_id, currency, amount_minor FROM currency_salary_records WHERE deleted=0
    UNION ALL
    SELECT 'adjustment', account_id, currency, adjustment_minor
      FROM currency_account_reconciliation_adjustments WHERE reversed_at IS NULL
  `,
    )
    .iterate() as Iterable<{
    kind: 'income' | 'expense' | 'salary' | 'adjustment';
    accountId: string;
    currency: Currency;
    minor: number;
  }>;
  for (const { kind, accountId, currency, minor } of singles)
    yield { kind, accountId, amount: currencyMoney(currency, minor) };

  const transfers = db
    .prepare(
      `
    SELECT from_account_id, to_account_id, currency, sent_minor, received_minor
      FROM currency_transfers WHERE deleted=0
  `,
    )
    .iterate() as Iterable<{
    from_account_id: string;
    to_account_id: string;
    currency: Currency;
    sent_minor: number;
    received_minor: number;
  }>;
  for (const row of transfers) {
    yield {
      kind: 'transfer',
      fromAccountId: row.from_account_id,
      toAccountId: row.to_account_id,
      sent: currencyMoney(row.currency, row.sent_minor),
      received: currencyMoney(row.currency, row.received_minor),
    };
  }
}

/** All-dates book balances. Loan and investment facts are still strictly CNY. */
export function projectedCurrencyBalances(db: Db, at: number) {
  return db.transaction(() => {
    const records = db
      .prepare(
        `
      SELECT id, currency, initial_balance_minor, deleted, include_in_assets
      FROM currency_accounts ORDER BY sort_order, name, id
    `,
      )
      .all() as Opening[];
    // Keep deleted accounts in the replay so the other side of a transfer survives.
    const accounts = records.map((row) => ({
      id: row.id,
      opening: currencyMoney(row.currency, row.initial_balance_minor),
    }));
    const live = new Set(records.filter((row) => !row.deleted).map((row) => row.id));
    const included = new Set(
      records.filter((row) => live.has(row.id) && row.include_in_assets).map((row) => row.id),
    );
    const { movements, positions } = readLoanMovements(db);
    const { items, holdings } = readInvestments(db);
    for (const { id } of positions) {
      accounts.push({ id, opening: currencyMoney('CNY', 0) });
      included.add(id);
    }
    for (const { id, accountId } of holdings) {
      accounts.push({ id, opening: currencyMoney('CNY', 0) });
      if (included.has(accountId)) included.add(id);
    }

    function* postings(): Generator<CurrencyPosting> {
      yield* cashPostings(db);
      for (const { fromAccountId, toAccountId, amountCents } of movements) {
        yield {
          kind: 'loan',
          accountId: fromAccountId,
          amount: currencyMoney('CNY', -amountCents),
        };
        yield { kind: 'loan', accountId: toAccountId, amount: currencyMoney('CNY', amountCents) };
      }
      for (const { accountId, amountCents } of investmentChanges(items))
        yield { kind: 'investment', accountId, amount: currencyMoney('CNY', amountCents) };
    }
    const flows = currencyAccountFlows(accounts, postings());
    return {
      accounts: flows.filter((row) => live.has(row.accountId)),
      sheet: currencyBalanceSheet(
        flows.filter((row) => included.has(row.accountId)),
        at,
        [],
      ),
    };
  })();
}
