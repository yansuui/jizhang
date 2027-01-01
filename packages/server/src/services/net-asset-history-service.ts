import { holdingAccountId, investmentChanges, computeNetAssetHistory, netAssetCents, parseStatsMonth, StatsWindowInputError, type NetAssetHistoryInput, type NetAssetSnapshot } from '@jizhang/shared';
import { readInvestments } from './investment-events.js';
import { readLoanMovements } from './loan-movements.js';
import type { Db } from '../db/index.js';
import { mapLedgerTransactionRow, type LedgerTransactionRow } from './ledger-row-mapping.js';
import { NotFoundError, ValidationError } from './transaction-errors.js';

const ZONE_OFFSET = 8 * 3_600_000;
const ALL_DATES = 8_640_000_000_000_000;
interface AccountRow {
  id: string; name: string; disabled: number; include_in_assets: number; initial_balance_cents: number;
}
const totals = ({ at, assetsCents, liabilitiesCents, netCents }: NetAssetSnapshot) => ({ at, assetsCents, liabilitiesCents, netCents });

/** Read-only reconstruction; deliberately neither stores balances nor guesses opening dates. */
export class NetAssetHistoryService {
  constructor(private readonly db: Db, private readonly options: { now?: (() => number) | undefined } = {}) {}

  get(query: Record<string, unknown>) {
    const allowed = new Set(['months', 'endMonth', 'accountId']);
    for (const [key, value] of Object.entries(query)) {
      if (!allowed.has(key) || typeof value !== 'string' || value.trim() === '') {
        throw new ValidationError('净资产筛选包含未知、空白或重复字段。');
      }
    }
    const rawMonths = query['months'] ?? '6';
    if (typeof rawMonths !== 'string' || !/^[1-9][0-9]?$/.test(rawMonths) || Number(rawMonths) > 60) {
      throw new ValidationError('months 必须为 1 至 60。');
    }
    const months = Number(rawMonths);
    const now = this.options.now?.() ?? Date.now();
    const currentMonth = new Date(now + ZONE_OFFSET).toISOString().slice(0, 7);
    const endMonth = query['endMonth'] ?? currentMonth;
    const accountId = query['accountId'] as string | undefined;
    if (accountId !== undefined && (accountId.length > 128 || accountId.trim() !== accountId)) {
      throw new ValidationError('accountId 必须为完整的账户编号。');
    }
    try {
      const { year, month } = parseStatsMonth(endMonth);
      if ((endMonth as string) > currentMonth || year * 12 + month - months < 2000 * 12) {
        throw new ValidationError('历史区间必须在 2000 年至当前月份之间。');
      }
      const boundaries = Array.from({ length: months + 1 }, (_, index) => Date.UTC(year, month - months + index, 1) - ZONE_OFFSET);
      return this.db.transaction(() => {
        const available = this.db.prepare(
          'SELECT id, name, disabled, include_in_assets, initial_balance_cents FROM accounts WHERE deleted = 0 ORDER BY sort_order, name, id',
        ).all() as AccountRow[];
        const investments = readInvestments(this.db);
        const owners = new Map(available.map(account => [account.id, account]));
        for (const holding of investments.holdings) {
          const owner = owners.get(holding.accountId);
          if (owner) available.push({ ...owner, id: holding.id, name: owner.name + ' · 持仓', initial_balance_cents: 0 });
        }
        const { movements, positions } = readLoanMovements(this.db);
        for (const position of positions) {
          available.push({ ...position, disabled: 0, include_in_assets: 1, initial_balance_cents: 0 });
        }
        if (accountId !== undefined && !available.some((row) => row.id === accountId)) throw new NotFoundError('Account not found.');
        const accounts = available.filter((row) => accountId === undefined ? row.include_in_assets === 1 : row.id === accountId);
        const ids = new Set(accounts.map((row) => row.id));
        const transactions = this.db.prepare(
          'SELECT id, type, amount_cents, category_id, account_id, date, is_refund FROM transactions WHERE deleted = 0',
        ).all() as (LedgerTransactionRow & { account_id: string })[];
        const salaries = this.db.prepare('SELECT account_id, amount_cents, date FROM salary_records WHERE deleted = 0').all() as
          { account_id: string; amount_cents: number; date: number }[];
        const transfers = this.db.prepare('SELECT from_account_id, to_account_id, amount_cents, date FROM transfers WHERE deleted = 0').all() as
          { from_account_id: string; to_account_id: string; amount_cents: number; date: number }[];
        const adjustments = this.db.prepare('SELECT account_id, adjustment_cents, recorded_at, reversed_at FROM account_reconciliation_adjustments').all() as
          { account_id: string; adjustment_cents: number; recorded_at: number; reversed_at: number | null }[];
        const input: NetAssetHistoryInput = {
          investmentChanges: investmentChanges(investments.items).filter(row => ids.has(row.accountId)),
          accounts: accounts.map((row) => ({ id: row.id, initialBalanceCents: row.initial_balance_cents })),
          transactions: transactions.filter((row) => ids.has(row.account_id)).map((row) => ({ ...mapLedgerTransactionRow(row), accountId: row.account_id })),
          salaries: salaries.filter((row) => ids.has(row.account_id)).map((row) => ({ accountId: row.account_id, amountCents: row.amount_cents, date: row.date })),
          transfers: transfers.filter((row) => ids.has(row.from_account_id) || ids.has(row.to_account_id)).map((row) => ({ fromAccountId: row.from_account_id, toAccountId: row.to_account_id, amountCents: row.amount_cents, date: row.date }))
            .concat(movements.filter(row => ids.has(row.fromAccountId) || ids.has(row.toAccountId))),
          adjustments: adjustments.filter((row) => ids.has(row.account_id)).map((row) => ({ accountId: row.account_id, amountCents: row.adjustment_cents, date: row.recorded_at, reversedAt: row.reversed_at })),
        };
        const instants = [boundaries[0]! - 1, ...boundaries.slice(1).map((end) => Math.min(end - 1, now)), now, ALL_DATES];
        const snapshots = computeNetAssetHistory(input, instants);
        const opening = snapshots[0]!;
        const closing = snapshots[months]!;
        const asOfNow = snapshots[months + 1]!;
        const current = snapshots[months + 2]!;
        const complete = accounts.length === 0;
        const holdings = investments.items.filter(item => ids.has(holdingAccountId(item.accountId)));
        // Entries are ordered by effective time, including ties broken by revision.
        const missingPrices = Array<number>(months).fill(0);
        for (const item of holdings) {
          let cursor = 0;
          for (let index = 0; index < months; index++) {
            while (cursor < item.entries.length && item.entries[cursor]!.date <= instants[index + 1]!) cursor++;
            if (item.entries[cursor - 1]?.missingPrice) missingPrices[index] = missingPrices[index]! + 1;
          }
        }
        const valuationWarnings = holdings.length ? ['持仓使用各时点最近一次手动报价，尚未报价的持仓按剩余成本暂计。'] : [];
        const futureEntryCount = [...input.transactions, ...input.salaries, ...input.transfers].filter((row) => row.date > now).length
          + input.adjustments.filter((row) => row.date > now || (row.reversedAt !== null && row.reversedAt > now)).length;
        return {
          months, endMonth, accountId: accountId ?? null, timeZone: 'Asia/Shanghai' as const, calculatedAt: now,
          basis: 'current-ledger-current-scope' as const, openingBalancePolicy: 'unknown-date-carried-back' as const,
          from: boundaries[0]!, to: Math.min(boundaries[months]!, now + 1), complete,
          warnings: complete ? [] : ['期初生效日期和账户设置变更未留存，期初余额暂计入所有历史时点，历史数据不完整。', '按当前账户范围和现有账目回溯；补记、更正、删除及恢复会重算历史，不代表当时已记录的余额。', ...valuationWarnings],
          availableAccounts: available.map((row) => ({ id: row.id, name: row.name, disabled: row.disabled === 1, includeInAssets: row.include_in_assets === 1 })),
          opening: totals(opening), closing: totals(closing), asOfNow: totals(asOfNow), current: { ...totals(current), at: now },
          changeCents: netAssetCents(BigInt(closing.netCents) - BigInt(opening.netCents)),
          futureEntryCount, futureNetCents: netAssetCents(BigInt(current.netCents) - BigInt(asOfNow.netCents)),
          points: snapshots.slice(1, months + 1).map((snapshot, index) => ({
            ...(holdings.length > 0 && { missingPriceCount: missingPrices[index] }),
            ...totals(snapshot), month: new Date(boundaries[index]! + ZONE_OFFSET).toISOString().slice(0, 7), complete,
          })),
          contributions: accounts.map((account, index) => ({
            accountId: account.id, name: account.name, disabled: account.disabled === 1, includeInAssets: account.include_in_assets === 1,
            openingBalanceEffectiveAt: null, openingBalanceCents: opening.items[index]!.balanceCents,
            closingBalanceCents: closing.items[index]!.balanceCents, currentBalanceCents: current.items[index]!.balanceCents,
            changeCents: netAssetCents(BigInt(closing.items[index]!.balanceCents) - BigInt(opening.items[index]!.balanceCents)),
          })),
        };
      })();
    } catch (error) {
      if (error instanceof RangeError || error instanceof StatsWindowInputError) throw new ValidationError(error.message);
      throw error;
    }
  }
}
