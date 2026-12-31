import { createHash } from 'node:crypto';
import {
  DEFAULT_SPENDING_ALERT_SETTINGS, detectSpendingAlerts, spendingAlertWindow, validateSpendingAlertSettings,
  type SpendingAlertCandidate, type SpendingAlertSettings, type SpendingExpense,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { MonthlyBudgetService } from './monthly-budget-service.js';
import { ConflictError, ValidationError } from './transaction-errors.js';

const PAGE_SIZE = 50;
const ORDER = { large: 0, duplicate: 1, spike: 2, budget: 3 };
const ID = /^[0-9a-f]{64}$/;
interface Preferences {
  revision: number;
  settings: SpendingAlertSettings;
}
interface Expense extends SpendingExpense {
  accountName: string;
  categoryName: string;
}
interface Alert extends Omit<SpendingAlertCandidate, 'transactionIds'> {
  id: string;
  categoryName: string | null;
  transactions: Omit<Expense, 'accountId' | 'categoryId'>[];
}

function checked<T>(fn: () => T): T {
  try { return fn(); } catch (error) {
    if (error instanceof RangeError) throw new ValidationError(error.message);
    throw error;
  }
}

function requireMonth(value: unknown): string {
  if (typeof value !== 'string') throw new ValidationError('请选择一个有效的月份。');
  checked(() => spendingAlertWindow(value));
  return value;
}

// Dismiss an individual purchase only while its matching facts are unchanged. Monthly
// warnings stay dismissed as more bills arrive, except when a budget reaches its limit.
function alertKey(item: SpendingAlertCandidate, originals: Expense[], settings: SpendingAlertSettings) {
  switch (item.kind) {
    case 'large':
    case 'duplicate':
      return [item.kind === 'large' ? settings.largeCents : settings.duplicateMinutes,
        originals.map(row => [row.id, row.date, row.accountId, row.amountCents])];
    case 'spike': return [settings.spikePercent];
    case 'budget': return [settings.budgetPercent, item.baselineCents, item.amountCents >= item.baselineCents!];
  }
}

export class SpendingAlertsService {
  private readonly key: string;
  constructor(private readonly db: Db, private readonly userId: string, private readonly now: () => number = Date.now) {
    this.key = 'spending-alerts:' + JSON.stringify(userId);
  }

  private read(key: string): unknown {
    const row = this.db.prepare('SELECT value_json FROM settings WHERE key = ?').get(key) as { value_json: string } | undefined;
    return row ? JSON.parse(row.value_json) : undefined;
  }

  private write(key: string, value: unknown, now: number) {
    this.db.prepare('INSERT INTO settings (key, value_json, updated_at) VALUES (?, ?, ?) ' +
      'ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at')
      .run(key, JSON.stringify(value), now);
  }

  private preferences(): Preferences {
    const stored = this.read(this.key) as Preferences | undefined;
    if (stored === undefined) return { revision: 0, settings: { ...DEFAULT_SPENDING_ALERT_SETTINGS } };
    if (!Number.isSafeInteger(stored?.revision) || stored.revision < 1) throw new Error('Invalid spending alert revision.');
    return { revision: stored.revision, settings: validateSpendingAlertSettings(stored.settings) };
  }

  private ignored(month: string): Set<string> {
    const ids = this.read(this.key + ':' + month);
    if (ids === undefined) return new Set();
    if (!Array.isArray(ids) || !ids.every(id => typeof id === 'string' && ID.test(id))) {
      throw new Error('Invalid spending alert dismissals.');
    }
    return new Set(ids);
  }

  private alerts(month: string, settings: SpendingAlertSettings, ignored: Set<string>): Alert[] {
    if (!settings.enabled) return [];
    const budgets = settings.budgetPercent === null ? [] : new MonthlyBudgetService(this.db).limits(month);
    const { largeCents, duplicateMinutes, spikePercent } = settings;
    if (largeCents === null && duplicateMinutes === null && spikePercent === null && !budgets.length) return [];
    const { historyFrom, from, to } = spendingAlertWindow(month);
    const since = spikePercent === null ? from - (duplicateMinutes ?? 0) * 60_000 : historyFrom;
    // One row per expense. Keep the names of inactive accounts and historical categories.
    // No transfer, salary, refund link, pending plan, note, tag or attachment enters this query.
    const expenses = this.db.prepare(
      `SELECT t.id, t.date, t.amount_cents AS amountCents, t.category_id AS categoryId, t.account_id AS accountId,
              COALESCE(NULLIF(a.name,''), '历史账户') AS accountName,
              COALESCE(NULLIF(c.name,''), '历史分类') AS categoryName
         FROM transactions t
         LEFT JOIN accounts a ON a.id = t.account_id
         LEFT JOIN categories c ON c.id = t.category_id
        WHERE t.deleted = 0 AND t.type = 0 AND t.date >= ? AND t.date < ?`,
    ).all(since, to) as Expense[];
    const candidates = checked(() => detectSpendingAlerts({ month, settings, expenses, budgets }));
    const rows = new Map(expenses.map(row => [row.id, row]));
    const results: Alert[] = [];
    for (const item of candidates) {
      const { transactionIds, ...summary } = item;
      const originals = transactionIds.map(id => rows.get(id)!);
      const identity = [this.userId, month, item.kind, item.categoryId, alertKey(item, originals, settings)];
      const id = createHash('sha256').update(JSON.stringify(identity)).digest('hex');
      if (ignored.has(id)) continue;
      results.push({ id, ...summary, categoryName: item.categoryId === null ? null : originals[0]!.categoryName,
        transactions: originals.map(({ id, date, amountCents, accountName, categoryName }) =>
          ({ id, date, amountCents, accountName, categoryName })),
      });
    }
    return results.sort((a, b) => b.transactions[0]!.date - a.transactions[0]!.date || ORDER[a.kind] - ORDER[b.kind]);
  }

  private page(month: string, prefs: Preferences, alerts: Alert[], offset: number) {
    const info = { userId: this.userId, month, ...prefs };
    const hash = createHash('sha256').update(JSON.stringify(info));
    for (const alert of alerts) hash.update(JSON.stringify(alert));
    return { ...info, offset, limit: PAGE_SIZE, total: alerts.length, items: alerts.slice(offset, offset + PAGE_SIZE),
      snapshot: hash.digest('hex') };
  }

  list(query: Record<string, unknown>) {
    if (Object.keys(query).some(key => key !== 'month' && key !== 'offset')) throw new ValidationError('存在未知提醒查询字段。');
    const month = requireMonth(query['month'] === undefined
      ? new Date(this.now() + 8 * 3_600_000).toISOString().slice(0, 7) : query['month']);
    const offset = query['offset'] === undefined ? '0' : query['offset'];
    if (typeof offset !== 'string' || !/^(0|[1-9][0-9]*)$/.test(offset) || !Number.isSafeInteger(Number(offset))) {
      throw new ValidationError('offset 必须为非负安全整数。');
    }
    return this.db.transaction(() => {
      const prefs = this.preferences();
      return this.page(month, prefs, this.alerts(month, prefs.settings, this.ignored(month)), Number(offset));
    })();
  }

  change(action: 'settings' | 'ignore', input: unknown) {
    if (typeof input !== 'object' || input === null || Array.isArray(input)) throw new ValidationError('请提交完整的提醒请求。');
    const body = input as Record<string, unknown>;
    const fields = ['month', 'expectedUserId', 'expectedRevision', action === 'settings' ? 'settings' : 'alertId'];
    if (Object.keys(body).length !== fields.length || fields.some(key => !Object.hasOwn(body, key))) {
      throw new ValidationError('提醒请求缺少字段或包含未知字段。');
    }
    const month = requireMonth(body['month']);
    const expected = body['expectedRevision'];
    const user = body['expectedUserId'];
    if (typeof expected !== 'number' || !Number.isSafeInteger(expected) || expected < 0 || typeof user !== 'string' || !user.trim()) {
      throw new ValidationError('请提供有效的用户和提醒版本。');
    }
    if (user !== this.userId) throw new ConflictError('登录账号已改变，请重新打开提醒。');
    const id = body['alertId'];
    if (action === 'ignore' && (typeof id !== 'string' || !ID.test(id))) throw new ValidationError('提醒编号无效。');
    const settings = action === 'settings' ? checked(() => validateSpendingAlertSettings(body['settings'])) : null;
    return this.db.transaction(() => {
      const current = this.preferences();
      if (current.revision !== expected || expected === Number.MAX_SAFE_INTEGER) {
        throw new ConflictError('提醒已更新，请刷新后重新核对。');
      }
      const now = this.now();
      const prefs = { revision: expected + 1, settings: settings ?? current.settings };
      const ignored = this.ignored(month);
      const alerts = this.alerts(month, prefs.settings, ignored);
      if (action === 'ignore') {
        const index = alerts.findIndex(alert => alert.id === id);
        if (index === -1) throw new ConflictError('该提醒已变化或已忽略，请刷新后核对。');
        ignored.add(alerts[index]!.id);
        alerts.splice(index, 1);
        this.write(this.key + ':' + month, [...ignored], now);
      }
      this.write(this.key, prefs, now);
      return this.page(month, prefs, alerts, 0);
    }).immediate();
  }
}
