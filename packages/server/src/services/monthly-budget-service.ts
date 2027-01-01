import { parseStatsMonth } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { StatsService } from './stats-service.js';
import { safeCents } from './report-totals.js';
import { ConflictError, ValidationError } from './transaction-errors.js';

interface BudgetConfig {
  revision: number;
  totalCents: number;
  categories: { categoryId: string; limitCents: number }[];
  payDay: number | null;
}

const DAY = 86_400_000;
const KEY = 'monthly-budget:';
const empty = (): BudgetConfig => ({ revision: 0, totalCents: 0, categories: [], payDay: null });

function cents(value: unknown): number {
  if (typeof value !== 'number' || !Number.isSafeInteger(value) || value < 0) {
    throw new ValidationError('预算必须为非负安全整数分。');
  }
  return value;
}

export class MonthlyBudgetService {
  private readonly now: () => number;
  constructor(private readonly db: Db, options: { now?: (() => number) | undefined } = {}) {
    this.now = options.now ?? Date.now;
  }

  private month(value?: unknown): string {
    const month = value === undefined ? new Date(this.now() + 8 * 3_600_000).toISOString().slice(0, 7) : value;
    try { parseStatsMonth(month); } catch { throw new ValidationError('month 必须为 YYYY-MM。'); }
    return month as string;
  }

  private read(month: string): BudgetConfig {
    const row = this.db.prepare('SELECT value_json FROM settings WHERE key = ?').get(KEY + month) as
      { value_json: string } | undefined;
    return row ? JSON.parse(row.value_json) as BudgetConfig : empty();
  }

  /** Read only the configured limits when the caller already has the expense facts. */
  limits(month: string): { categoryId: string | null; limitCents: number }[] {
    const config = this.read(this.month(month));
    if (!config.revision) return [];
    return [{ categoryId: null, limitCents: config.totalCents }, ...config.categories];
  }

  /** Compare a report's gross expenses to this month's limits without computing forecasts. */
  deviations(month: string, report: ReturnType<StatsService['report']>) {
    return this.compareLimits(this.read(this.month(month)), report);
  }

  private compareLimits(config: BudgetConfig, report: ReturnType<StatsService['report']>) {
    if (!config.revision) return null;
    const compare = (limitCents: number, usedCents: number) =>
      ({ limitCents, usedCents, remainingCents: safeCents(limitCents - usedCents) });
    const amounts = new Map(report.expenseCategories.map(item => [item.categoryId, item.amountCents]));
    const lookup = this.db.prepare('SELECT name FROM categories WHERE id = ?');
    const categories = config.categories.map(({ categoryId, limitCents }) => {
      const row = lookup.get(categoryId) as { name: string } | undefined;
      return { categoryId, name: row?.name ?? '历史分类', ...compare(limitCents, amounts.get(categoryId) ?? 0) };
    });
    return { revision: config.revision, ...compare(config.totalCents, report.summary.expenseCents), categories };
  }

  save(input: Record<string, unknown>) {
    const month = this.month(input['month']);
    if (Object.keys(input).some((key) => !['month', 'expectedRevision', 'totalCents', 'categories', 'payDay'].includes(key))) {
      throw new ValidationError('存在未知预算字段。');
    }
    const expectedRevision = cents(input['expectedRevision']);
    const totalCents = cents(input['totalCents']);
    const payDay = input['payDay'] ?? null;
    if (payDay !== null && (typeof payDay !== 'number' || !Number.isInteger(payDay) || payDay < 1 || payDay > 31)) {
      throw new ValidationError('发薪日必须为 1 至 31 或 null。');
    }
    const raw = input['categories'];
    if (!Array.isArray(raw) || raw.length > 200) throw new ValidationError('分类预算最多 200 项。');
    const seen = new Set<string>();
    const categories = raw.map((entry: unknown) => {
      if (typeof entry !== 'object' || entry === null || Array.isArray(entry)) throw new ValidationError('分类预算格式无效。');
      const item = entry as Record<string, unknown>;
      const id = item['categoryId'];
      if (typeof id !== 'string' || seen.has(id) || Object.keys(item).some((key) => !['categoryId', 'limitCents'].includes(key))) {
        throw new ValidationError('分类预算必须使用唯一的分类编号。');
      }
      seen.add(id);
      const usable = this.db.prepare(
        'SELECT id FROM categories WHERE id = ? AND type = 0 AND deleted = 0 AND NOT EXISTS (SELECT 1 FROM categories AS child WHERE child.parent_id = categories.id AND child.deleted = 0)',
      ).get(id);
      if (!usable) throw new ValidationError('请选择可用的末级支出分类。');
      return { categoryId: id, limitCents: cents(item['limitCents']) };
    });
    const sum = categories.reduce((total, item) => safeCents(total + item.limitCents), 0);
    if (sum > totalCents) throw new ValidationError('分类限额合计不能超过月预算。');
    return this.db.transaction(() => {
      const current = this.read(month);
      if (current.revision !== expectedRevision) throw new ConflictError('预算已变化，请刷新后核对。');
      const revision = safeCents(current.revision + 1);
      const config: BudgetConfig = { revision, totalCents, categories, payDay };
      this.db.prepare(
        'INSERT INTO settings (key, value_json, updated_at) VALUES (?, ?, ?) ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at',
      ).run(KEY + month, JSON.stringify(config), this.now());
      return this.get(month);
    }).immediate();
  }

  get(value?: unknown) {
    return this.withHistory(value).budget;
  }

  /** Keep the trend from the same read that supplied this month's gross expense. */
  withHistory(value?: unknown) {
    const month = this.month(value);
    return this.db.transaction(() => {
      const config = this.read(month);
      const now = this.now();
      const report = new StatsService(this.db, { now: () => now }).report({ kind: 'month', month });
      const { from, to } = report.window;
      const days = Math.round((to - from) / DAY);
      const elapsed = Math.max(0, Math.min(days, Math.floor((now - from) / DAY) + 1));
      const daysRemaining = now < from ? days : now >= to ? 0 : days - elapsed + 1;
      const alerts: { id: string; title: string; threshold: number }[] = [];
      const metrics = (limit: number, used: number, id: string, title: string) => {
        const remainingCents = safeCents(limit - used);
        const usageBps = limit === 0 ? null : safeCents(Number(BigInt(used) * 10_000n / BigInt(limit)));
        const threshold = used > 0 && used >= limit ? 100 : limit > 0 && BigInt(used) * 100n >= BigInt(limit) * 80n ? 80 : null;
        if (threshold !== null) alerts.push({ id: month + ':' + config.revision + ':' + id + ':' + threshold, title, threshold });
        return {
          usedCents: used, remainingCents, usageBps,
          dailyAvailableCents: daysRemaining === 0 ? 0 : Math.floor(Math.max(0, remainingCents) / daysRemaining),
          projectedCents: elapsed === 0 ? 0 : safeCents(Number((BigInt(used) * BigInt(days) + BigInt(elapsed - 1)) / BigInt(elapsed))),
        };
      };
      const totals = metrics(config.totalCents, report.summary.expenseCents, 'total', '月预算');
      const categories = (this.compareLimits(config, report)?.categories ?? []).map(({ categoryId, name, limitCents, usedCents }) => ({
        categoryId, name, limitCents, ...metrics(limitCents, usedCents, categoryId, name),
      }));
      let daysUntilPayDay: number | null = null;
      if (config.payDay !== null && now >= from && now < to) {
        const today = new Date(now + 8 * 3_600_000);
        const year = today.getUTCFullYear();
        const index = today.getUTCMonth();
        let pay = Date.UTC(year, index, Math.min(config.payDay, days));
        const startToday = Date.UTC(year, index, today.getUTCDate());
        if (pay < startToday) pay = Date.UTC(year, index + 1, Math.min(config.payDay, new Date(Date.UTC(year, index + 2, 0)).getUTCDate()));
        daysUntilPayDay = Math.round((pay - startToday) / DAY);
      }
      const budget = {
        month, revision: config.revision, configured: config.revision > 0,
        totalCents: config.totalCents, payDay: config.payDay, daysUntilPayDay,
        from, to, daysRemaining, ...totals, categories,
        refundIncomeCents: report.summary.refundIncomeCents,
        alerts: config.revision === 0 ? [] : alerts,
        basis: 'gross-expense' as const,
      };
      return { budget, history: report.trend.items.filter(item => item.month < month).slice(-3) };
    })();
  }
}
