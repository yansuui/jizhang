import { createHash } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import { dateOnly, dueDatesBetween, recurringWindow } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { requireFinancialOperationId, runFinancialOperation } from './financial-operation-store.js';
import { MonthlyBudgetService } from './monthly-budget-service.js';
import { MAX_LOOKBACK_PERIODS, RecurringService, type RecurringOccurrenceDto } from './recurring-service.js';
import { safeCents } from './report-totals.js';
import { ConflictError, ValidationError } from './transaction-errors.js';
import { assertAccountUsable } from './transaction-service.js';

const DAY = 86_400_000;
const PAGE_SIZE = 50;
const KEY = 'fixed-expense-reminder:';

interface ExpenseOccurrence {
  id: string;
  ruleId: string;
  plannedDate: number;
  amountCents: number;
  status: RecurringOccurrenceDto['status'];
  accountId: string;
  accountName: string;
  categoryName: string;
  disabled: number;
  note: string;
  updatedAt: number;
  transactionId: string | null;
  actualDate: number | null;
  actualCents: number | null;
}

interface Candidate {
  id: string;
  updatedAt: number;
  accountId: string;
  accountUpdatedAt: number;
  categoryName: string;
  note: string;
  date: number;
  amountCents: number;
}

function validate(ok: unknown): asserts ok {
  if (!ok) throw new ValidationError('请核对周期项目、提醒天数和账单。');
}

function current(ok: unknown): asserts ok {
  if (!ok) throw new ConflictError('周期项目或账单已变化，请刷新后重新核对。');
}

export class FixedExpenseService {
  constructor(private readonly db: Db, private readonly actorId: string, private readonly now = Date.now) {}

  private reminderDays(id: string): number | null {
    const value = this.db.prepare('SELECT value_json FROM settings WHERE key=?').pluck().get(KEY + id);
    return typeof value === 'string' ? JSON.parse(value) as number | null : 3;
  }

  // The planned date and snapshot amount belong to the schedule. Only the
  // linked, still-live expense contributes to actuals, in its own posting month.
  private occurrences(from: number, to: number) {
    return this.db.prepare(`
      SELECT o.id, o.rule_id AS ruleId, o.planned_date AS plannedDate, o.status,
        o.amount_cents AS amountCents, o.account_id AS accountId, a.name AS accountName,
        a.disabled, c.name AS categoryName, o.note, o.updated_at AS updatedAt,
        o.transaction_id AS transactionId, t.date AS actualDate, t.amount_cents AS actualCents
      FROM recurring_occurrences o
      JOIN accounts a ON a.id=o.account_id JOIN categories c ON c.id=o.category_id
      LEFT JOIN transactions t ON o.status='confirmed' AND t.id=o.transaction_id
        AND t.type=0 AND t.deleted=0 AND t.is_refund=0 AND t.account_id=o.account_id
      WHERE o.deleted=0 AND o.type=0 AND (o.status='pending'
        OR (o.planned_date>=@from AND o.planned_date<@to) OR (t.date>=@from AND t.date<@to))
      ORDER BY o.planned_date DESC, o.id
    `).all({ from, to }) as ExpenseOccurrence[];
  }

  list(query: Record<string, unknown> = {}) {
    validate(Object.keys(query).length === 0);
    return this.withBudget().fixed;
  }

  withBudget() {
    return this.db.transaction(() => {
      const calculatedAt = this.now();
      const clock = { now: () => calculatedAt };
      const today = dateOnly(calculatedAt);
      const { budget, history } = new MonthlyBudgetService(this.db, clock).withHistory();
      const { month, from, to, usedCents, totalCents, configured } = budget;
      const inMonth = (date: number) => date >= from && date < to;
      const snapshots = new Map<string, number>();
      const occupied = new Map<string, Set<number>>();
      let estimatedCents = 0;
      let actualCents = 0;
      let pendingCents = 0;
      let ungeneratedCents = 0;
      let reviewCount = 0;
      const occurrences = this.occurrences(from, to).map(({ disabled, ...row }) => {
        if (inMonth(row.plannedDate)) {
          // For budget suggestions replace confirmed estimates with real charges in their
          // posting month. Unconfirmed amounts are kept separate from those actuals.
          if (row.status === 'pending') pendingCents = safeCents(pendingCents + row.amountCents);
          if (row.status === 'confirmed' && row.actualCents === null) reviewCount++;
          if (row.status !== 'ignored') {
            estimatedCents = safeCents(estimatedCents + row.amountCents);
            snapshots.set(row.ruleId, safeCents((snapshots.get(row.ruleId) ?? 0) + row.amountCents));
          }
          const dates = occupied.get(row.ruleId) ?? new Set<number>();
          dates.add(row.plannedDate);
          occupied.set(row.ruleId, dates);
        }
        if (row.actualDate !== null && inMonth(row.actualDate)) {
          actualCents = safeCents(actualCents + row.actualCents!);
        }
        return { ...row, disabled: !!disabled };
      });
      const recurring = new RecurringService(this.db, clock);
      const account = this.db.prepare('SELECT name, disabled FROM accounts WHERE id=? AND deleted=0');
      const items = recurring.listRules().filter(rule => rule.type === 0).map(rule => {
        const row = account.get(rule.accountId) as { name: string; disabled: number } | undefined;
        const disabled = !row || !!row.disabled;
        const active = rule.enabled && !disabled;
        const window = active ? recurringWindow(rule, today, MAX_LOOKBACK_PERIODS) : null;
        const due = window?.selected ?? [];
        const future = window ? recurring.nextOpenDate(rule, window.nextCursor) : null;
        const upcoming = future === null ? [] : dueDatesBetween(rule.frequency, rule.anchorDate, future, to - 1);
        const dates = [...due, ...upcoming].filter(date => inMonth(date) && !occupied.get(rule.id)?.has(date));
        const ungenerated = safeCents(dates.length * rule.amountCents);
        ungeneratedCents = safeCents(ungeneratedCents + ungenerated);
        estimatedCents = safeCents(estimatedCents + ungenerated);
        const nextDate = due.includes(today) ? today : future;
        const reminderDays = this.reminderDays(rule.id);
        return {
          ...rule, accountName: row?.name ?? '历史账户', disabled, nextDate, reminderDays,
          reminder: nextDate !== null && reminderDays !== null && nextDate <= today + reminderDays * DAY,
          dueCount: due.length, hasOlderDue: rule.hasOlderDue || !!window?.overflow,
          estimatedCents: safeCents(ungenerated + (snapshots.get(rule.id) ?? 0)),
        };
      });
      const fixed = { userId: this.actorId, calculatedAt, month, from, to, estimatedCents, actualCents,
        budgetUsedCents: usedCents, budgetTotalCents: configured ? totalCents : null, items, occurrences };
      const commitments = { actualCents, pendingCents, ungeneratedCents, reviewCount };
      return { budget, history, fixed, commitments };
    })();
  }

  private pending(recurring: RecurringService, id: unknown) {
    validate(typeof id === 'string' && id.length > 0);
    const item = recurring.occurrence(id);
    current(item.type === 0 && item.status === 'pending');
    return item;
  }

  // Amounts may change at renewal. Show exact amounts first, never infer a
  // match. The same query is run again under the write lock for the chosen id.
  private sources(item: RecurringOccurrenceDto, now: number, id: string | null = null) {
    return this.db.prepare(`
      SELECT t.id, t.date, t.note, t.amount_cents AS amountCents, t.updated_at AS updatedAt,
        a.id AS accountId, a.updated_at AS accountUpdatedAt, c.name AS categoryName
      FROM transactions t JOIN accounts a ON a.id=t.account_id JOIN categories c ON c.id=t.category_id
      WHERE t.type=0 AND t.deleted=0 AND t.is_refund=0 AND a.disabled=0 AND a.deleted=0
        AND t.account_id=@account AND t.date>=@start AND t.date<@end AND t.date<=@now
        AND (@id IS NULL OR t.id=@id)
        AND t.id NOT IN (SELECT transaction_id FROM recurring_occurrences WHERE deleted=0 AND transaction_id IS NOT NULL)
        AND NOT EXISTS (SELECT 1 FROM loan_repayments WHERE interest_transaction_id=t.id)
        AND NOT EXISTS (SELECT 1 FROM installment_payments WHERE fee_transaction_id=t.id)
      ORDER BY (t.amount_cents=@amount) DESC, ABS(t.date-@date), t.id
    `).iterate({ account: item.accountId, start: item.plannedDate - 3 * DAY, end: item.plannedDate + 4 * DAY,
      now, id, amount: item.amountCents, date: item.plannedDate }) as IterableIterator<Candidate>;
  }

  // A second device may import a charge after the last page was reviewed.
  // Keep only the requested page but verify the whole candidate set before
  // posting a new expense. Matching only needs the selected source to agree.
  private candidatePage(item: RecurringOccurrenceDto, now: number, offset: number) {
    const items: Candidate[] = [];
    const revision = createHash('sha256');
    let count = 0;
    for (const candidate of this.sources(item, now)) {
      revision.update(JSON.stringify(candidate) + '\n');
      if (count >= offset && items.length < PAGE_SIZE) items.push(candidate);
      count++;
    }
    return { items, offset, hasMore: count > offset + PAGE_SIZE, revision: revision.digest('hex') };
  }

  candidates(query: Record<string, unknown>) {
    const { occurrenceId, offset = '0' } = query;
    validate(Object.keys(query).every(key => key === 'occurrenceId' || key === 'offset'));
    validate(typeof offset === 'string' && /^(0|[1-9]\d{0,8})$/.test(offset));
    return this.db.transaction(() => {
      const item = this.pending(new RecurringService(this.db), occurrenceId);
      assertAccountUsable(this.db, item.accountId);
      return { userId: this.actorId, occurrenceId: item.id, updatedAt: item.updatedAt,
        ...this.candidatePage(item, this.now(), Number(offset)) };
    })();
  }

  post(body: unknown) {
    validate(body && typeof body === 'object' && !Array.isArray(body));
    const input = body as Record<string, unknown>;
    const operationId = requireFinancialOperationId(input.operationId);
    const now = this.now();
    return runFinancialOperation(this.db, {
      operationId, actorId: this.actorId, method: 'POST', resource: '/api/v1/recurring/fixed-expenses/actions',
      canonicalPayload: input, now,
    }, () => {
      const { action, ruleId, expectedUpdatedAt, reminderDays, source } = input;
      const fields = (...keys: string[]) => validate(Object.keys(input)
        .every(key => ['operationId', 'expectedUserId', 'action', ...keys].includes(key)));
      current(input.expectedUserId === this.actorId);
      const recurring = new RecurringService(this.db, { now: () => now, actorId: this.actorId });
      let transactionId: string | null = null;
      if (action === 'generate') {
        fields();
        recurring.generateDue(true);
      } else if (action === 'reminder' || action === 'skip') {
        validate(typeof ruleId === 'string' && Number.isSafeInteger(expectedUpdatedAt));
        const rule = recurring.getRule(ruleId);
        current(rule.type === 0 && rule.updatedAt === expectedUpdatedAt);
        if (action === 'skip') {
          fields('ruleId', 'expectedUpdatedAt', 'plannedDate');
          validate(typeof input.plannedDate === 'number' && Number.isSafeInteger(input.plannedDate));
          recurring.skipNext(rule.id, input.plannedDate);
        } else {
          fields('ruleId', 'expectedUpdatedAt', 'expectedReminderDays', 'reminderDays');
          validate(reminderDays === null || (typeof reminderDays === 'number' &&
            Number.isInteger(reminderDays) && reminderDays >= 0 && reminderDays <= 30));
          current(input.expectedReminderDays === this.reminderDays(rule.id));
          this.db.prepare(`INSERT INTO settings(key,value_json,updated_at) VALUES (?,?,?)
            ON CONFLICT(key) DO UPDATE SET value_json=excluded.value_json, updated_at=excluded.updated_at`)
            .run(KEY + rule.id, JSON.stringify(reminderDays), now);
        }
      } else {
        validate(action === 'match' || action === 'confirm' || action === 'ignore');
        const extra = action === 'match' ? ['source'] : action === 'confirm' ? ['expectedCandidateRevision'] : [];
        fields('occurrenceId', 'expectedUpdatedAt', ...extra);
        const item = this.pending(recurring, input.occurrenceId);
        validate(Number.isSafeInteger(expectedUpdatedAt));
        current(item.updatedAt === expectedUpdatedAt);
        if (action === 'ignore') {
          recurring.ignoreOccurrence(item.id);
        } else if (action === 'confirm') {
          assertAccountUsable(this.db, item.accountId);
          validate(typeof input.expectedCandidateRevision === 'string');
          current(input.expectedCandidateRevision === this.candidatePage(item, now, 0).revision);
          transactionId = recurring.confirmOccurrence(item.id).transaction.id;
        } else {
          validate(source && typeof source === 'object' && 'id' in source && typeof source.id === 'string');
          const [selected] = this.sources(item, now, source.id);
          current(selected && isDeepStrictEqual(selected, source));
          transactionId = selected.id;
          this.db.prepare(`UPDATE recurring_occurrences SET status='confirmed', transaction_id=?, updated_at=?
            WHERE id=?`).run(transactionId, now, item.id);
        }
      }
      return { statusCode: 201, response: { request: input, transactionId } };
    }).response;
  }
}
