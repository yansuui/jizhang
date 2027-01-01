import { ledgerFlowCents, transferFlowCents, type AccountLike, type AccountFlowTransaction, type SalaryReceipt, type TransferLike, type BalanceSheet } from './account-balance.js';

import type { InvestmentChange } from './investments.js';

export interface NetAssetHistoryInput {
  readonly accounts: readonly AccountLike[];
  readonly transactions: readonly AccountFlowTransaction[];
  readonly salaries: readonly (SalaryReceipt & { readonly date: number })[];
  readonly transfers: readonly (TransferLike & { readonly date: number })[];
  readonly investmentChanges?: readonly InvestmentChange[];
  readonly adjustments: readonly { readonly accountId: string; readonly amountCents: number; readonly date: number; readonly reversedAt: number | null }[];
}

export interface NetAssetSnapshot extends BalanceSheet {
  readonly at: number;
  readonly items: readonly { readonly accountId: string; readonly balanceCents: number }[];
}

/** Fail rather than round financial facts or aggregates outside the safe integer range. */
export function netAssetCents(value: bigint): number {
  const number = Number(value);
  if (!Number.isSafeInteger(number)) throw new RangeError('净资产金额超出安全整数范围，请选择单个账户。');
  return number;
}

function integer(value: number): bigint {
  if (!Number.isSafeInteger(value)) throw new RangeError('净资产历史包含无效的金额或时间。');
  return BigInt(value);
}

/**
 * Reconstruct the CURRENT ledger at inclusive instants, using its CURRENT account scope.
 * Opening dates were never stored: callers must disclose that opening balances are carried
 * back, and must not present these points as complete observed historical snapshots.
 * Backdated edits/deletion/restoration restate the series. Reconciliation reversals, whose
 * timestamps ARE retained, cancel at their reversal instant rather than erasing the past.
 * One sorted event pass serves every point; no balances or snapshots are persisted.
 */
export function computeNetAssetHistory(input: NetAssetHistoryInput, instants: readonly number[]): NetAssetSnapshot[] {
  if (instants.some((at, index) => !Number.isSafeInteger(at) || (index > 0 && at < instants[index - 1]!))) {
    throw new RangeError('净资产历史时点必须按时间排列。');
  }
  const balances = new Map(input.accounts.map((account) => [account.id, integer(account.initialBalanceCents)]));
  const events: { accountId: string; date: number; amount: bigint }[] = [];
  const add = (accountId: string, date: number, amount: number) => {
    if (!balances.has(accountId)) return;
    integer(date);
    events.push({ accountId, date, amount: integer(amount) });
  };
  for (const row of input.transactions) add(row.accountId, row.date, ledgerFlowCents(row));
  for (const row of input.salaries) add(row.accountId, row.date, row.amountCents);
  for (const row of input.transfers) {
    for (const id of new Set([row.fromAccountId, row.toAccountId])) add(id, row.date, transferFlowCents(row, id));
  }
  for (const row of input.investmentChanges ?? []) add(row.accountId, row.date, row.amountCents);
  for (const row of input.adjustments) {
    add(row.accountId, row.date, row.amountCents);
    // Cancelling a future-effective correction cannot debit money before it took effect.
    if (row.reversedAt !== null) add(row.accountId, Math.max(row.date, row.reversedAt), -row.amountCents);
  }
  events.sort((a, b) => a.date - b.date);
  let cursor = 0;
  return instants.map((at) => {
    while (cursor < events.length && events[cursor]!.date <= at) {
      const event = events[cursor++]!;
      balances.set(event.accountId, balances.get(event.accountId)! + event.amount);
    }
    let assets = 0n;
    let liabilities = 0n;
    const items = input.accounts.map((account) => {
      const balance = balances.get(account.id)!;
      if (balance > 0n) assets += balance;
      else liabilities -= balance;
      return { accountId: account.id, balanceCents: netAssetCents(balance) };
    });
    return { at, items, assetsCents: netAssetCents(assets), liabilitiesCents: netAssetCents(liabilities), netCents: netAssetCents(assets - liabilities) };
  });
}
