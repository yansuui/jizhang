import { createHash } from 'node:crypto';
import { SpendingHabits, StatsWindowInputError } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { mapLedgerTransactionRow, type LedgerTransactionRow } from './ledger-row-mapping.js';
import { statsFilter } from './stats-filter.js';
import { ConflictError, ValidationError } from './transaction-errors.js';

type Fields = Record<string, unknown>;
interface Source extends LedgerTransactionRow {
  account_id: string;
  account_name: string;
  category_name: string;
  updated_at: number;
}
interface Entry {
  id: string;
  date: number;
  amountCents: number;
  categoryId: string;
  categoryName: string;
  accountId: string;
  accountName: string;
}
interface Page {
  group: string;
  side: 'current' | 'previous';
  offset: number;
}

const limit = 50;

function unsigned(value: unknown): number {
  if (
    typeof value !== 'string' ||
    !/^(0|[1-9]\d*)$/.test(value) ||
    !Number.isSafeInteger(Number(value))
  ) {
    throw new ValidationError('请核对查询时间和分页起点。');
  }
  return Number(value);
}

function matchRevision(expected: unknown, actual: string) {
  if (typeof expected !== 'string' || !expected) throw new ValidationError('缺少报表版本。');
  if (expected !== actual) throw new ConflictError('消费记录已变化，请刷新后重新核对。');
}

/** Rebuild the same anchored snapshot on every page and before any optional provider request. */
export class SpendingHabitsService {
  constructor(
    private readonly db: Db,
    private readonly userId: string,
    private readonly now = Date.now,
  ) {}

  overview({ at, ...filter }: Fields) {
    return this.read(filter, at === undefined ? undefined : unsigned(at)).report;
  }

  entries({ at, revision, group, side, offset, ...filter }: Fields) {
    if (typeof group !== 'string' || !group || (side !== 'current' && side !== 'previous')) {
      throw new ValidationError('请选择一组支出和对应区间。');
    }
    const page = {
      group,
      side,
      offset: offset === undefined ? 0 : unsigned(offset),
    } satisfies Page;
    const { report, items } = this.read(filter, unsigned(at), page);
    matchRevision(revision, report.revision);
    const selected = [report.total, ...report.categories, ...report.slots].find(
      (g) => g.id === group,
    );
    if (!selected) throw new ValidationError('请选择当前报表中的支出分组。');
    return {
      userId: this.userId,
      revision,
      ...page,
      limit,
      items,
      total: selected[side].count,
      amountCents: selected[side].amountCents,
    };
  }

  confirmed({ expectedUserId, at, revision, ...filter }: Fields) {
    if (typeof expectedUserId !== 'string' || typeof at !== 'number') {
      throw new ValidationError('请核对账号和报表时间。');
    }
    if (expectedUserId !== this.userId) throw new ConflictError('登录账号已变化，请重新打开统计。');
    const { report } = this.read(filter, at);
    matchRevision(revision, report.revision);
    return report;
  }

  private read(filter: Fields, at?: number, page?: Page) {
    const { period, accountId } = statsFilter(filter);
    const now = this.now();
    const anchor = at ?? now;
    if (
      !Number.isSafeInteger(anchor) ||
      anchor > now ||
      anchor < Date.parse('2000-01-01T00:00:00+08:00')
    ) {
      throw new ValidationError('报表时间无效。');
    }
    try {
      const habits = new SpendingHabits(period, anchor);
      const digest = createHash('sha256');
      digest.update(JSON.stringify([this.userId, accountId, habits.window, habits.previousWindow]));
      const items: Entry[] = [];
      let matched = 0;
      // No joins to refund sources or splits. A refund only belongs to its receipt account.
      this.db.transaction(() => {
        const rows = this.db
          .prepare(
            `
          SELECT t.id, t.type, t.amount_cents, t.category_id, t.date, t.is_refund, t.updated_at, t.account_id,
                 COALESCE(c.name, t.category_id) AS category_name, COALESCE(a.name, t.account_id) AS account_name
            FROM transactions t
            LEFT JOIN categories c ON c.id = t.category_id
            LEFT JOIN accounts a ON a.id = t.account_id
           WHERE t.deleted = 0 AND (t.type = 0 OR t.is_refund = 1)
             AND t.date >= ? AND t.date < ? ${accountId === undefined ? '' : 'AND t.account_id = ?'}
           ORDER BY t.date DESC, t.id ASC`,
          )
          .iterate(
            habits.previousWindow.from,
            habits.window.to,
            ...(accountId === undefined ? [] : [accountId]),
          ) as IterableIterator<Source>;
        for (const row of rows) {
          digest.update(JSON.stringify(row));
          const member = habits.record(mapLedgerTransactionRow(row), row.category_name);
          if (
            !page ||
            !member ||
            member.side !== page.side ||
            !['all', member.slot, member.category].includes(page.group)
          )
            continue;
          if (matched++ < page.offset || items.length >= limit) continue;
          items.push({
            id: row.id,
            date: row.date,
            amountCents: row.amount_cents,
            categoryId: row.category_id,
            categoryName: row.category_name,
            accountId: row.account_id,
            accountName: row.account_name,
          });
        }
      })();
      const report = {
        userId: this.userId,
        accountId: accountId ?? null,
        revision: digest.digest('hex'),
        ...habits.result(),
      };
      return { report, items };
    } catch (error) {
      if (error instanceof StatsWindowInputError) throw new ValidationError(error.message);
      throw error;
    }
  }
}
