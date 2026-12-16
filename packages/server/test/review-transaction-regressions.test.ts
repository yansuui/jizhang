/**
 * Focused regressions for project-defect-review findings 07, 08 and 12.
 *
 * Every fixture is an in-memory SQLite ledger built from the current migrations.
 */
import Database from 'better-sqlite3';
import { randomUUID } from 'node:crypto';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { closeDatabase, initializeDatabase, type Db } from '../src/db/index.js';
import { TransactionService, type TransactionDto } from '../src/services/transaction-service.js';
import { FinancialFundService } from '../src/services/financial-fund-service.js';
import { readFundSummary } from '../src/services/financial-fund-summary.js';
import { financialTransactionToken } from '../src/services/financial-purpose-store.js';
import { TagCatalogService } from '../src/services/tag-catalog-service.js';

const NOW = Date.UTC(2026, 8, 11, 12, 0, 0);
const BILL_DATE = Date.UTC(2026, 7, 3, 12, 0, 0);
const FROM = Date.UTC(2026, 7, 1);
const TO = Date.UTC(2026, 8, 1);
const FOOD = 'builtin-expense-food';
const INCOME_OTHER = 'builtin-income-other';
const INCOME_SALARY = 'builtin-income-salary';
const REFUND = 'builtin-income-refund';
const ACCOUNT = 'builtin-default-account';

const exp = { type: 0, amountCents: 10000, categoryId: FOOD, accountId: ACCOUNT, date: BILL_DATE };
const inc = { type: 1, amountCents: 10000, categoryId: INCOME_OTHER, accountId: ACCOUNT, date: BILL_DATE };

let db: Db;
let tx: TransactionService;
let fund: FinancialFundService;

function tokenOf(row: TransactionDto): string {
  return financialTransactionToken({ ...row, deleted: false });
}

function allocate(row: TransactionDto, expectedFundConfigRevision = 0) {
  return fund.allocateIncome(
    {
      operationId: randomUUID(),
      transactionId: row.id,
      expectedTransactionToken: tokenOf(row),
      expectedFundConfigRevision,
    },
    'tester',
  );
}

function allocationRow(id: string): { revision: number; status: string; amount_cents: number } | undefined {
  return db
    .prepare('SELECT revision, status, amount_cents FROM financial_fund_income_allocations WHERE transaction_id = ?')
    .get(id) as { revision: number; status: string; amount_cents: number } | undefined;
}

function allocationRevisionCount(id: string): number {
  return (
    db
      .prepare('SELECT COUNT(*) AS n FROM financial_fund_income_allocation_revisions WHERE transaction_id = ?')
      .get(id) as { n: number }
  ).n;
}

beforeEach(() => {
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  tx = new TransactionService(db, { now: () => NOW, actorId: 'tester' });
  fund = new FinancialFundService(db, { now: () => NOW, serverTimeZone: 'UTC' });
});
afterEach(() => closeDatabase(db));

describe('finding 07: expired income allocations are not reported as confirmed', () => {
  it('hides the marker after an amount edit, keeps history, and reconfirms explicitly', () => {
    const income = tx.create(inc);
    allocate(income);
    expect(tx.getById(income.id)?.fundIncomeAllocated).toBe(true);
    expect(tx.list().items[0]?.fundIncomeAllocated).toBe(true);
    expect(readFundSummary(db, NOW).totals.funded).toEqual({
      growth: 2500,
      reserve: 1500,
      essentials: 5000,
      joy: 1000,
    });

    const changed = tx.update(income.id, { amountCents: 20000 });
    expect(changed.fundIncomeAllocated).toBeUndefined();
    expect(tx.getById(income.id)?.fundIncomeAllocated).toBeUndefined();
    expect(tx.list().items[0]?.fundIncomeAllocated).toBeUndefined();

    const summary = readFundSummary(db, NOW);
    expect(summary.totals.funded).toEqual({ growth: 0, reserve: 0, essentials: 0, joy: 0 });
    expect(summary.coverage).toMatchObject({
      complete: false,
      unassignedTransactionCount: 1,
      unassignedTransactionCents: 20000,
    });
    // The old decision is retained for audit, but is no longer an active allocation.
    expect(allocationRevisionCount(income.id)).toBe(1);
    expect(allocationRow(income.id)).toMatchObject({ revision: 1, status: 'invalidated', amount_cents: 10000 });

    const reconfirmed = allocate(changed);
    expect(reconfirmed.allocation.revision).toBe(2);
    expect(reconfirmed.allocation.targets.essentials).toBe(10000);
    expect(tx.getById(income.id)?.fundIncomeAllocated).toBe(true);
    expect(tx.list().items[0]?.fundIncomeAllocated).toBe(true);
    expect(allocationRow(income.id)).toMatchObject({ revision: 2, status: 'active', amount_cents: 20000 });
    expect(allocationRevisionCount(income.id)).toBe(2);
    const after = readFundSummary(db, NOW);
    expect(after.totals.funded).toEqual({
      growth: 5000,
      reserve: 3000,
      essentials: 10000,
      joy: 2000,
    });
    expect(after.coverage).toMatchObject({ complete: true, unassignedTransactionCount: 0 });
  });

  it('keeps the confirmation across note and tag edits only', () => {
    const income = tx.create(inc);
    allocate(income);
    const edited = tx.update(income.id, { note: 'only note', tags: ['标签'] });
    expect(edited.fundIncomeAllocated).toBe(true);
    expect(tx.getById(income.id)?.fundIncomeAllocated).toBe(true);
    expect(tx.list().items[0]?.fundIncomeAllocated).toBe(true);
    expect(allocationRow(income.id)).toMatchObject({ revision: 1, status: 'active' });
    expect(readFundSummary(db, NOW).coverage).toMatchObject({ complete: true, issueCount: 0 });
  });

  it('expires the allocation for category, account, date, type and refund-flag source edits', () => {
    db.prepare(
      `INSERT INTO accounts (id, name, type, initial_balance_cents, sort_order, is_builtin, deleted, updated_at)
       VALUES ('review-second-account', 'Second', 0, 0, 1, 0, 0, ?)`,
    ).run(NOW);

    for (const change of [
      { categoryId: INCOME_SALARY },
      { accountId: 'review-second-account' },
      { date: BILL_DATE - 86400000 },
      { type: 0, categoryId: FOOD },
    ] as const) {
      const income = tx.create(inc);
      allocate(income);
      const updated = tx.update(income.id, change);
      expect(updated.fundIncomeAllocated).toBeUndefined();
      expect(tx.getById(income.id)?.fundIncomeAllocated).toBeUndefined();
      expect(tx.list().items[0]?.fundIncomeAllocated).toBeUndefined();
      expect(allocationRow(income.id)?.status).toBe('invalidated');
      expect(allocationRevisionCount(income.id)).toBe(1);
    }

    // Existing refund→non-refund behavior still invalidates and hides the marker.
    const refundIncome = tx.create({ ...inc, categoryId: REFUND, isRefund: true });
    expect(refundIncome.fundIncomeAllocated).toBe(true);
    const ordinary = tx.update(refundIncome.id, { isRefund: false });
    expect(ordinary.fundIncomeAllocated).toBeUndefined();
    expect(allocationRow(refundIncome.id)?.status).toBe('invalidated');
  });

  it('never reports a stale active row left by a raw/AI edit, and explicit reallocation still wins', () => {
    const income = tx.create(inc);
    allocate(income);
    db.prepare('UPDATE transactions SET amount_cents = ? WHERE id = ?').run(20000, income.id);

    expect(tx.getById(income.id)?.fundIncomeAllocated).toBeUndefined();
    expect(tx.list().items[0]?.fundIncomeAllocated).toBeUndefined();
    const stale = readFundSummary(db, NOW);
    expect(stale.totals.funded).toEqual({ growth: 0, reserve: 0, essentials: 0, joy: 0 });
    expect(stale.coverage).toMatchObject({
      complete: false,
      issueCount: 1,
      unassignedTransactionCount: 1,
      unassignedTransactionCents: 20000,
    });

    const current = tx.getByIdOrThrow(income.id);
    const response = allocate(current);
    expect(response.allocation.revision).toBe(2);
    expect(tx.getById(income.id)?.fundIncomeAllocated).toBe(true);
    expect(allocationRow(income.id)).toMatchObject({ revision: 2, status: 'active' });
    expect(allocationRevisionCount(income.id)).toBe(2);
  });

  it('hides the marker in the trash while preserving restore behavior', () => {
    const income = tx.create(inc);
    allocate(income);
    tx.softDelete(income.id);
    expect(tx.getById(income.id, true)?.fundIncomeAllocated).toBeUndefined();
    expect(tx.listDeleted()[0]?.fundIncomeAllocated).toBeUndefined();
    expect(readFundSummary(db, NOW).totals.funded).toEqual({ growth: 0, reserve: 0, essentials: 0, joy: 0 });

    const restored = tx.restore(income.id);
    expect(restored.fundIncomeAllocated).toBe(true);
    expect(readFundSummary(db, NOW).totals.funded.essentials).toBe(5000);
  });
});

describe('finding 08: converting a linked original keeps links, but only existing ones', () => {
  it('keeps existing refund links after the original becomes income and reconfirms refund notes', () => {
    const original = tx.create(exp);
    const firstRefund = tx.create({
      ...inc,
      categoryId: REFUND,
      amountCents: 3000,
      isRefund: true,
      refundLinkedTxIds: [original.id],
    });
    const secondRefund = tx.create({
      ...inc,
      categoryId: REFUND,
      amountCents: 2000,
      isRefund: true,
      refundLinkedTxIds: [original.id],
    });

    // The conversion remains accepted; the legacy links are preserved for explicit review.
    const converted = tx.update(original.id, { type: 1, categoryId: INCOME_OTHER });
    expect(converted).toMatchObject({ type: 1, categoryId: INCOME_OTHER });
    expect(tx.getRefundsForExpense(original.id).sort()).toEqual([firstRefund.id, secondRefund.id].sort());
    expect(
      db
        .prepare('SELECT refund_tx_id, original_tx_id FROM refund_links ORDER BY refund_tx_id')
        .all(),
    ).toHaveLength(2);

    // Refund editors resubmit the current links on a note-only save: the existing
    // now-non-expense link must stay acceptable instead of failing validation.
    const edited = tx.update(firstRefund.id, { note: 'only note', refundLinkedTxIds: [original.id] });
    expect(edited).toMatchObject({ isRefund: true, note: 'only note' });
    expect(edited.refundLinkedTxIds).toEqual([original.id]);
    const editedSecond = tx.update(secondRefund.id, { note: 'second note', refundLinkedTxIds: [original.id] });
    expect(editedSecond.refundLinkedTxIds).toEqual([original.id]);

    // A NEW link to income (even alongside the preserved link) is still rejected atomically.
    const newIncome = tx.create({ ...inc, categoryId: INCOME_OTHER });
    expect(() =>
      tx.update(firstRefund.id, { note: 'must not land', refundLinkedTxIds: [original.id, newIncome.id] }),
    ).toThrowError(expect.objectContaining({ statusCode: 400, code: 'VALIDATION' }));
    expect(tx.getById(firstRefund.id)).toMatchObject({ note: 'only note' });
    expect(tx.getById(firstRefund.id)?.refundLinkedTxIds).toEqual([original.id]);
    expect(() =>
      tx.update(secondRefund.id, { refundLinkedTxIds: [newIncome.id] }),
    ).toThrowError(expect.objectContaining({ statusCode: 400, code: 'VALIDATION' }));

    // Explicitly adding a valid expense, removing the stale link, or clearing all links works.
    const validExpense = tx.create({ ...exp, categoryId: FOOD, note: 'valid target' });
    const added = tx.update(firstRefund.id, { refundLinkedTxIds: [original.id, validExpense.id] });
    expect(added.refundLinkedTxIds).toEqual([original.id, validExpense.id]);
    const removed = tx.update(firstRefund.id, { refundLinkedTxIds: [validExpense.id] });
    expect(removed.refundLinkedTxIds).toEqual([validExpense.id]);
    expect(tx.getRefundsForExpense(original.id)).toEqual([secondRefund.id]);
    const cleared = tx.update(secondRefund.id, { refundLinkedTxIds: [] });
    expect(cleared.refundLinkedTxIds).toEqual([]);
    expect(tx.getRefundsForExpense(original.id)).toEqual([]);
  });

  it('rejects deleted or missing originals, and allows re-adding after the original is restored as expense', () => {
    const original = tx.create(exp);
    const refundIncome = tx.create({
      ...inc,
      categoryId: REFUND,
      amountCents: 3000,
      isRefund: true,
      refundLinkedTxIds: [original.id],
    });
    tx.softDelete(original.id);
    expect(
      db.prepare('SELECT COUNT(*) AS n FROM refund_links WHERE original_tx_id = ?').get(original.id),
    ).toEqual({ n: 0 });
    expect(() =>
      tx.update(refundIncome.id, { refundLinkedTxIds: [original.id] }),
    ).toThrowError(expect.objectContaining({ statusCode: 400, code: 'VALIDATION' }));
    // Restoring does not revive the cleared link, but re-adding the live expense is valid.
    tx.restore(original.id);
    const relinked = tx.update(refundIncome.id, { refundLinkedTxIds: [original.id] });
    expect(relinked.refundLinkedTxIds).toEqual([original.id]);

    // An orphan existing link row (transaction no longer exists) is still not-found rejection.
    const orphanRefund = tx.create({
      ...inc,
      categoryId: REFUND,
      amountCents: 1000,
      isRefund: true,
    });
    db.prepare(
      'INSERT INTO refund_links (id, refund_tx_id, original_tx_id, created_at) VALUES (?, ?, ?, ?)',
    ).run('legacy-orphan-link', orphanRefund.id, 'missing-original', NOW);
    expect(() =>
      tx.update(orphanRefund.id, { note: 'edit', refundLinkedTxIds: ['missing-original'] }),
    ).toThrowError(expect.objectContaining({ statusCode: 400, code: 'VALIDATION' }));
  });

  it('allows conversion after soft-delete removed the links, and still rejects linking a refund to income', () => {
    const original = tx.create(exp);
    const refundIncome = tx.create({
      ...inc,
      categoryId: REFUND,
      amountCents: 3000,
      isRefund: true,
      refundLinkedTxIds: [original.id],
    });
    tx.softDelete(original.id);
    expect(
      db.prepare('SELECT COUNT(*) AS n FROM refund_links WHERE original_tx_id = ?').get(original.id),
    ).toEqual({ n: 0 });
    tx.restore(original.id);
    const converted = tx.update(original.id, { type: 1, categoryId: INCOME_OTHER });
    expect(converted).toMatchObject({ type: 1, categoryId: INCOME_OTHER });

    const income = tx.create({ ...inc, categoryId: INCOME_SALARY });
    expect(() =>
      tx.update(refundIncome.id, { refundLinkedTxIds: [income.id] }),
    ).toThrowError(expect.objectContaining({ statusCode: 400, code: 'VALIDATION' }));
  });
});

describe('finding 12: exact tag filters compare decoded values', () => {
  function catalog(): TagCatalogService {
    return new TagCatalogService(db, () => NOW);
  }

  it('distinguises case, quotes, backslash, non-ASCII and pattern characters for tag and tagId', () => {
    const workBill = tx.create({ ...exp, amountCents: 4100, note: 'work', tags: ['work', 'A"B'] });
    const upperBill = tx.create({ ...exp, amountCents: 1700, note: 'upper', tags: ['WORK'] });
    const slashBill = tx.create({ ...exp, amountCents: 300, note: 'slash', tags: ['A\\B'] });
    const patternBill = tx.create({ ...exp, amountCents: 400, note: 'pattern', tags: ['50%_'] });
    const chineseBill = tx.create({ ...exp, amountCents: 900, note: 'chinese', tags: ['出差'] });
    tx.create({ ...exp, amountCents: 100, note: 'longer chinese', tags: ['出差费'] });
    const malformed = tx.create({ ...exp, amountCents: 500, note: 'malformed', tags: ['placeholder'] });
    db.prepare('UPDATE transactions SET tags_json = ? WHERE id = ?').run('not json', malformed.id);

    const tags = catalog().list();
    const idOf = (name: string) => {
      const found = tags.find((tag) => tag.name === name);
      expect(found).toBeDefined();
      return found!.id;
    };

    const exactTotal = (query: { tag?: string; tagId?: string }) => tx.list(query).total;
    expect(exactTotal({ tag: 'work' })).toBe(1);
    expect(tx.list({ tag: 'work' }).items[0]?.id).toBe(workBill.id);
    expect(exactTotal({ tagId: idOf('work') })).toBe(1);
    expect(tx.list({ tagId: idOf('work') }).items[0]?.id).toBe(workBill.id);
    expect(exactTotal({ tag: 'WORK' })).toBe(1);
    expect(exactTotal({ tagId: idOf('WORK') })).toBe(1);
    expect(tx.list({ tagId: idOf('WORK') }).items[0]?.id).toBe(upperBill.id);

    expect(exactTotal({ tag: 'A"B' })).toBe(1);
    expect(tx.list({ tag: 'A"B' }).items[0]?.id).toBe(workBill.id);
    expect(tx.list({ tagId: idOf('A"B') }).items[0]?.id).toBe(workBill.id);
    expect(exactTotal({ tag: 'A\\B' })).toBe(1);
    expect(tx.list({ tag: 'A\\B' }).items[0]?.id).toBe(slashBill.id);
    expect(tx.list({ tagId: idOf('A\\B') }).items[0]?.id).toBe(slashBill.id);

    expect(exactTotal({ tag: '50%_' })).toBe(1);
    expect(tx.list({ tag: '50%_' }).items[0]?.id).toBe(patternBill.id);
    expect(exactTotal({ tag: '5%' })).toBe(0);
    expect(exactTotal({ tag: 'work%' })).toBe(0);

    expect(exactTotal({ tag: '出差' })).toBe(1);
    expect(tx.list({ tag: '出差' }).items[0]?.id).toBe(chineseBill.id);
    expect(exactTotal({ tagId: idOf('出差') })).toBe(1);

    const daily = (query: { tag?: string; tagId?: string }) =>
      tx.dailySummary({ from: FROM, to: TO, timeZone: 'UTC', ...query }).items[0];
    expect(daily({ tag: 'work' })).toMatchObject({ expenseCents: 4100, count: 1 });
    expect(daily({ tagId: idOf('work') })).toMatchObject({ expenseCents: 4100, count: 1 });
    expect(daily({ tag: 'WORK' })).toMatchObject({ expenseCents: 1700, count: 1 });
    expect(daily({ tagId: idOf('WORK') })).toMatchObject({ expenseCents: 1700, count: 1 });
    expect(daily({ tag: 'A"B' })).toMatchObject({ expenseCents: 4100, count: 1 });
    expect(daily({ tagId: idOf('A"B') })).toMatchObject({ expenseCents: 4100, count: 1 });
    expect(daily({ tag: '50%_' })).toMatchObject({ expenseCents: 400, count: 1 });
    expect(daily({ tag: '5%' })).toBeUndefined();
  });

  it('keeps hierarchy descendants exact and case-sensitive for list and daily summary', () => {
    const root = catalog().create('Grp');
    const child = catalog().create('subWork', root.id);
    const parentBill = tx.create({ ...exp, amountCents: 600, note: 'parent', tags: ['Grp'] });
    const childBill = tx.create({ ...exp, amountCents: 700, note: 'child', tags: ['subWork'] });
    const upperBill = tx.create({ ...exp, amountCents: 800, note: 'upper child', tags: ['SUBWORK'] });

    const rootList = tx.list({ tagId: root.id });
    expect(rootList.total).toBe(2);
    expect(rootList.items.map((item) => item.id).sort()).toEqual([parentBill.id, childBill.id].sort());
    expect(tx.list({ tagId: child.id }).total).toBe(1);
    expect(tx.list({ tagId: child.id }).items[0]?.id).toBe(childBill.id);
    expect(tx.list({ tag: 'subWork' }).total).toBe(1);
    expect(tx.list({ tag: 'SUBWORK' }).items[0]?.id).toBe(upperBill.id);
    expect(
      tx.dailySummary({ from: FROM, to: TO, timeZone: 'UTC', tagId: root.id }).items[0],
    ).toMatchObject({ expenseCents: 1300, count: 2 });
    expect(
      tx.dailySummary({ from: FROM, to: TO, timeZone: 'UTC', tag: 'subWork' }).items[0],
    ).toMatchObject({ expenseCents: 700, count: 1 });
  });

  it('keeps fuzzy search case-insensitive and substring-based', () => {
    tx.create({ ...exp, amountCents: 4100, note: 'lower', tags: ['work'] });
    tx.create({ ...exp, amountCents: 1700, note: 'upper', tags: ['WORK'] });
    tx.create({ ...exp, amountCents: 300, note: 'other', tags: ['network'] });
    expect(tx.list({ search: 'work' }).total).toBe(3);
    expect(tx.list({ search: 'WORK' }).total).toBe(3);
    expect(tx.list({ search: 'WORK' }).items.map((item) => item.amountCents).sort((a, b) => a - b)).toEqual([
      300, 1700, 4100,
    ]);
  });
});
