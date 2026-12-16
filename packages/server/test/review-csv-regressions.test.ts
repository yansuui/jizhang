/**
 * Regression tests for the December 2026 review findings 01, 02, 05 and 14:
 * ambiguous CSV names, empty fund purpose after purge, purpose audit revisions
 * after purge, and literal pipes in tags. Each ledger is in-memory SQLite.
 */
import Database from 'better-sqlite3';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { PortabilityService } from '../src/services/portability-service.js';
import { TransactionService } from '../src/services/transaction-service.js';
import { readFundPurposeFacts, writeFundPurpose } from '../src/services/financial-fund-purpose-store.js';
import { writeBillPurposeOverride } from '../src/services/financial-purpose-store.js';

const FOOD = 'builtin-expense-food';
const ACCOUNT = 'builtin-default-account';
const REFUND = 'builtin-income-refund';
const HEADER = 'id,date,type,amount,category,account,note,tags,isRefund,fundPurpose';
const DAY = new Date(2026, 8, 5).getTime();

let db: Db;
let service: PortabilityService;
let transactions: TransactionService;
let dataDir: string;

function addCategory(id: string, name: string, type: number): void {
  db.prepare(
    `INSERT INTO categories
       (id, name, type, icon, color, sort_order, is_builtin, deleted, updated_at)
     VALUES (?, ?, ?, 'x', 0, 99, 0, 0, 1)`,
  ).run(id, name, type);
}

function addAccount(id: string, name: string, type: number): void {
  db.prepare(
    `INSERT INTO accounts
       (id, name, type, initial_balance_cents, sort_order, is_builtin, deleted, updated_at)
     VALUES (?, ?, ?, 0, 99, 0, 0, 1)`,
  ).run(id, name, type);
}

function addTxn(overrides: Record<string, unknown> = {}): string {
  const id = (overrides['id'] as string | undefined) ?? 'txn-fixed';
  db.prepare(
    `INSERT INTO transactions
       (id, type, amount_cents, category_id, account_id, date, note, tags_json, is_refund, deleted, updated_at)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?)`,
  ).run(
    id,
    (overrides['type'] as number | undefined) ?? 0,
    (overrides['amountCents'] as number | undefined) ?? 10_000,
    (overrides['categoryId'] as string | undefined) ?? FOOD,
    (overrides['accountId'] as string | undefined) ?? ACCOUNT,
    (overrides['date'] as number | undefined) ?? DAY,
    (overrides['note'] as string | undefined) ?? '午饭',
    JSON.stringify((overrides['tags'] as string[] | undefined) ?? []),
    (overrides['isRefund'] as boolean | undefined) === true ? 1 : 0,
    Date.now(),
  );
  return id;
}

function csvOf(...lines: string[]): string {
  return [HEADER, ...lines].join('\n');
}

function transactionCount(): number {
  return (db.prepare('SELECT COUNT(*) AS c FROM transactions').get() as { c: number }).c;
}

function transferCount(): number {
  return (db.prepare('SELECT COUNT(*) AS c FROM transfers').get() as { c: number }).c;
}

function billEvents(id: string) {
  return db
    .prepare('SELECT id, transaction_id, revision, purpose, reason, operation_id, actor_id, created_at FROM financial_bill_purpose_events WHERE transaction_id = ? ORDER BY revision')
    .all(id);
}

beforeEach(() => {
  db = new Database(':memory:');
  db.pragma('foreign_keys = ON');
  initializeDatabase(db, null);
  dataDir = mkdtempSync(join(tmpdir(), 'jizhang-csv-review-'));
  transactions = new TransactionService(db, { now: () => Date.now(), actorId: 'tester' });
  service = new PortabilityService(db, {
    dataDir,
    dbFile: join(dataDir, 'jizhang.db'),
    actorId: 'tester',
  });
});

afterEach(() => {
  db.close();
  rmSync(dataDir, { recursive: true, force: true });
});

describe('review finding 01: CSV names resolve without ambiguous guesses', () => {
  it('resolves categories by row type and keeps the uniquely named account', () => {
    addCategory('income-food', '餐饮', 1);
    addAccount('card-credit', 'Card', 2);
    addTxn({ id: 'exp-card', type: 0, categoryId: FOOD, accountId: ACCOUNT, amountCents: 1_500 });
    addTxn({ id: 'inc-card', type: 1, categoryId: 'income-food', accountId: 'card-credit', amountCents: 20_000 });

    const csv = service.exportTransactionsCsv();
    db.prepare('DELETE FROM transactions').run();

    const result = service.importTransactionsCsv(csv);
    expect(result).toEqual({ inserted: 2, skipped: 0, total: 2 });

    const expense = db.prepare('SELECT category_id, account_id FROM transactions WHERE id = ?').get('exp-card') as {
      category_id: string;
      account_id: string;
    };
    const income = db.prepare('SELECT category_id, account_id FROM transactions WHERE id = ?').get('inc-card') as {
      category_id: string;
      account_id: string;
    };
    expect(expense.category_id).toBe(FOOD);
    expect(expense.account_id).toBe(ACCOUNT);
    expect(income.category_id).toBe('income-food');
    expect(income.account_id).toBe('card-credit');
  });

  it('uses the income category for refund rows and still normalises legacy expense refunds to 退款', () => {
    addCategory('income-food', '餐饮', 1);

    const incoming = service.importTransactionsCsv(
      csvOf('refund-new,2026-09-02,income,4.00,餐饮,默认账户,退款,,true,'),
    );
    expect(incoming.inserted).toBe(1);
    expect(
      db.prepare('SELECT type, category_id, is_refund FROM transactions WHERE id = ?').get('refund-new'),
    ).toMatchObject({ type: 1, category_id: 'income-food', is_refund: 1 });

    const legacy = service.importTransactionsCsv(
      csvOf('refund-legacy,2026-09-03,expense,3.00,餐饮,默认账户,,,true,'),
    );
    expect(legacy.inserted).toBe(1);
    expect(
      db.prepare('SELECT type, category_id, is_refund FROM transactions WHERE id = ?').get('refund-legacy'),
    ).toMatchObject({ type: 1, category_id: REFUND, is_refund: 1 });
  });

  it('rejects a category that exists only for the other type with the line number and commits nothing', () => {
    addCategory('income-salary', '测试薪资', 1);
    addCategory('only-expense', '只支出', 0);

    expect(() =>
      service.importTransactionsCsv(
        csvOf(
          'ok-income,2026-09-02,income,12.00,测试薪资,默认账户,工资,,false,',
          'bad-income,2026-09-02,income,10.00,只支出,默认账户,误用,,false,',
        ),
      ),
    ).toThrow(/Line 3: unknown category "只支出"/);
    expect(transactionCount()).toBe(0);
  });

  it('rejects duplicate live categories of the same type with the line number and commits nothing', () => {
    addCategory('income-salary', '测试薪资', 1);
    addCategory('expense-food-dup', '餐饮', 0);

    expect(() =>
      service.importTransactionsCsv(
        csvOf(
          'ok-income,2026-09-02,income,12.00,测试薪资,默认账户,工资,,false,',
          'amb-category,2026-09-02,expense,10.00,餐饮,默认账户,午饭,,false,',
        ),
      ),
    ).toThrow(/Line 3: category "餐饮" is ambiguous/);
    expect(transactionCount()).toBe(0);
  });

  it('rejects duplicate live same-name accounts and keeps the remaining unique live account', () => {
    addCategory('income-salary', '测试薪资', 1);
    addAccount('card-debit', 'Card', 1);
    addAccount('card-credit', 'Card', 2);
    const csv = csvOf(
      'ok-expense,2026-09-02,expense,10.00,餐饮,默认账户,,,false,',
      'amb-account,2026-09-02,income,20.00,测试薪资,Card,工资,,false,',
    );

    expect(() => service.importTransactionsCsv(csv)).toThrow(
      /Line 3: account "Card" is ambiguous/,
    );
    expect(transactionCount()).toBe(0);

    // Only live duplicates are ambiguous: a soft-deleted namesake does not block the one live match.
    db.prepare("UPDATE accounts SET deleted = 1 WHERE id = 'card-debit'").run();
    expect(service.importTransactionsCsv(csv).inserted).toBe(2);
    expect(
      db.prepare('SELECT account_id FROM transactions WHERE id = ?').get('amb-account'),
    ).toEqual({ account_id: 'card-credit' });
    expect(
      db.prepare('SELECT account_id FROM transactions WHERE id = ?').get('ok-expense'),
    ).toEqual({ account_id: ACCOUNT });
  });

  it('rejects ambiguous transfer account names on either side and keeps the unique live match', () => {
    addAccount('card-debit', 'Card', 1);
    addAccount('card-credit', 'Card', 2);
    addAccount('wallet', '钱包', 1);

    expect(() =>
      service.importTransfersCsv(
        'id,date,amount,from,to,note\n' +
          'tr-ok,2026-09-02,10.00,默认账户,钱包,\n' +
          'tr-from,2026-09-02,5.00,Card,默认账户,',
      ),
    ).toThrow(/Line 3: account "Card" is ambiguous/);
    expect(() =>
      service.importTransfersCsv(
        'id,date,amount,from,to,note\ntr-to,2026-09-02,5.00,默认账户,Card,',
      ),
    ).toThrow(/Line 2: account "Card" is ambiguous/);
    expect(transferCount()).toBe(0);

    db.prepare("UPDATE accounts SET deleted = 1 WHERE id = 'card-debit'").run();
    const csv =
      'id,date,amount,from,to,note\n' +
      'tr-ok,2026-09-02,10.00,默认账户,钱包,\n' +
      'tr-from,2026-09-02,5.00,Card,默认账户,';
    expect(service.importTransfersCsv(csv)).toEqual({ inserted: 2, skipped: 0, total: 2 });
    expect(
      db.prepare('SELECT from_account_id, to_account_id FROM transfers WHERE id = ?').get('tr-from'),
    ).toEqual({ from_account_id: 'card-credit', to_account_id: ACCOUNT });
  });
});

describe('review finding 02: empty exported purpose explicitly restores unassigned', () => {
  it.each(['purge', 'purgeAll'] as const)(
    'reimport after %s writes an explicit null instead of inheriting growth',
    (method) => {
      const id = 'empty-purpose-tx';
      addTxn({ id, note: '空用途', amountCents: 2_500 });
      const csv = service.exportTransactionsCsv();

      writeFundPurpose(db, id, 'growth', 'tester', null, Date.now(), true);
      const oldEvents = db
        .prepare('SELECT revision, purpose, source FROM financial_fund_purpose_events WHERE transaction_id = ? ORDER BY revision')
        .all(id) as { revision: number; purpose: string | null; source: string }[];
      expect(oldEvents).toHaveLength(1);
      expect(readFundPurposeFacts(db, id).purpose).toBe('growth');

      transactions.softDelete(id);
      if (method === 'purge') transactions.purge(id);
      else transactions.purgeAll();

      expect(db.prepare('SELECT 1 FROM transactions WHERE id = ?').get(id)).toBeUndefined();
      // The old fact row survives the purge and must be explicitly overwritten by the import.
      expect(readFundPurposeFacts(db, id).purpose).toBe('growth');

      expect(service.importTransactionsCsv(csv)).toEqual({ inserted: 1, skipped: 0, total: 1 });
      expect(readFundPurposeFacts(db, id)).toMatchObject({
        purpose: null,
        revision: 1,
        source: 'unresolved',
        status: 'unresolved',
      });
      const events = db
        .prepare('SELECT revision, purpose, source FROM financial_fund_purpose_events WHERE transaction_id = ? ORDER BY revision')
        .all(id) as { revision: number; purpose: string | null; source: string }[];
      expect(events).toHaveLength(1);
      expect(events[0]).toMatchObject({ revision: 1, purpose: 'growth', source: 'explicit' });
      expect(
        db.prepare('SELECT deleted, amount_cents FROM transactions WHERE id = ?').get(id),
      ).toEqual({ deleted: 0, amount_cents: 2_500 });
    },
  );

  it('fresh blank-purpose import stays unassigned at revision 0 without a fact row', () => {
    const csv = csvOf('fresh-blank,2026-09-02,expense,10.00,餐饮,默认账户,新账单,,false,');
    expect(service.importTransactionsCsv(csv).inserted).toBe(1);
    expect(readFundPurposeFacts(db, 'fresh-blank')).toEqual({
      purpose: null,
      revision: 0,
      source: 'unresolved',
      status: 'unresolved',
    });
    expect(
      db.prepare('SELECT 1 FROM financial_fund_purposes WHERE transaction_id = ?').get('fresh-blank'),
    ).toBeUndefined();
    expect(
      db.prepare('SELECT COUNT(*) AS c FROM financial_fund_purpose_events WHERE transaction_id = ?').get('fresh-blank'),
    ).toEqual({ c: 0 });
  });

  it('still writes a non-empty purpose from the CSV on reimport', () => {
    const id = 'named-purpose-tx';
    addTxn({ id });
    writeFundPurpose(db, id, 'reserve', 'tester', null, Date.now(), true);
    const csv = service.exportTransactionsCsv();
    writeFundPurpose(db, id, 'joy', 'tester', null, Date.now(), true);
    transactions.softDelete(id);
    transactions.purge(id);
    expect(readFundPurposeFacts(db, id).purpose).toBe('joy');

    expect(service.importTransactionsCsv(csv).inserted).toBe(1);
    expect(readFundPurposeFacts(db, id)).toMatchObject({ purpose: 'reserve', revision: 3, source: 'explicit' });
  });

  it('drops a previous explicit latch when a purged id is reimported with an empty purpose', () => {
    const id = 'reused-cleared';
    addTxn({ id });
    writeFundPurpose(db, id, 'joy', 'tester', null, Date.now(), true);
    writeFundPurpose(db, id, null, 'tester', null, Date.now(), true);
    expect(readFundPurposeFacts(db, id)).toMatchObject({ purpose: null, revision: 2, source: 'explicit' });
    const oldEvents = db
      .prepare('SELECT revision, purpose, source FROM financial_fund_purpose_events WHERE transaction_id = ? ORDER BY revision')
      .all(id);
    expect(oldEvents).toHaveLength(2);

    transactions.softDelete(id);
    transactions.purge(id);
    const csv = csvOf(`${id},2026-09-02,expense,10.00,餐饮,默认账户,,,false,`);
    expect(service.importTransactionsCsv(csv).inserted).toBe(1);
    expect(readFundPurposeFacts(db, id)).toEqual({
      purpose: null, revision: 2, source: 'unresolved', status: 'unresolved',
    });
    expect(
      db.prepare('SELECT revision, purpose, source FROM financial_fund_purpose_events WHERE transaction_id = ? ORDER BY revision').all(id),
    ).toEqual(oldEvents);
    // A legacy writer without a canonical explicit latch can now edit the new bill.
    writeFundPurpose(db, id, 'growth', 'tester', null, Date.now(), false);
    expect(readFundPurposeFacts(db, id)).toMatchObject({ purpose: 'growth', revision: 3, source: 'legacy-override' });
  });
});

describe('review finding 05: purpose audit revisions survive purge and CSV reimport', () => {
  it.each(['purge', 'purgeAll'] as const)(
    'reimports joy and essentials after %s without losing the old audit events',
    (method) => {
      const joy = transactions.create(
        { type: 0, amountCents: 12_000, categoryId: FOOD, accountId: ACCOUNT, date: DAY, note: 'joy bill', fundPurpose: 'joy' },
        'purge-joy',
      );
      const ess = transactions.create(
        { type: 0, amountCents: 8_000, categoryId: FOOD, accountId: ACCOUNT, date: DAY, note: 'essentials bill', fundPurpose: 'essentials' },
        'purge-ess',
      );
      expect(joy).toMatchObject({ financialPurpose: 'joy', fundPurpose: 'joy' });
      expect(ess).toMatchObject({ financialPurpose: 'essentials', fundPurpose: 'essentials' });

      const csv = service.exportTransactionsCsv();
      expect(csv).toContain('joy');
      expect(csv).toContain('essentials');
      const oldJoyEvents = billEvents('purge-joy');
      const oldEssEvents = billEvents('purge-ess');
      expect(oldJoyEvents).toHaveLength(1);
      expect(oldEssEvents).toHaveLength(1);
      expect(oldJoyEvents[0]).toMatchObject({ revision: 1, purpose: 'joy', reason: 'create' });
      expect(oldEssEvents[0]).toMatchObject({ revision: 1, purpose: 'essentials', reason: 'create' });

      transactions.softDelete('purge-joy');
      transactions.softDelete('purge-ess');
      if (method === 'purge') {
        transactions.purge('purge-joy');
        transactions.purge('purge-ess');
      } else {
        transactions.purgeAll();
      }
      expect(transactionCount()).toBe(0);

      // A bad file still rejects the whole import and leaves the old audit untouched.
      expect(() =>
        service.importTransactionsCsv(csv.replace(/,essentials(\n|$)/, ',invalid-purpose$1')),
      ).toThrow(/fundPurpose/);
      expect(transactionCount()).toBe(0);
      expect(billEvents('purge-joy')).toEqual(oldJoyEvents);

      expect(service.importTransactionsCsv(csv)).toEqual({ inserted: 2, skipped: 0, total: 2 });
      expect(
        db.prepare('SELECT financial_purpose, financial_purpose_revision, deleted FROM transactions WHERE id = ?').get('purge-joy'),
      ).toMatchObject({ financial_purpose: 'joy', financial_purpose_revision: 2, deleted: 0 });
      expect(
        db.prepare('SELECT financial_purpose, financial_purpose_revision, deleted FROM transactions WHERE id = ?').get('purge-ess'),
      ).toMatchObject({ financial_purpose: 'essentials', financial_purpose_revision: 2, deleted: 0 });
      expect(readFundPurposeFacts(db, 'purge-joy').purpose).toBe('joy');
      expect(readFundPurposeFacts(db, 'purge-ess').purpose).toBe('essentials');

      const nowJoyEvents = billEvents('purge-joy');
      const nowEssEvents = billEvents('purge-ess');
      expect(nowJoyEvents).toHaveLength(2);
      expect(nowEssEvents).toHaveLength(2);
      expect(nowJoyEvents[0]).toEqual(oldJoyEvents[0]);
      expect(nowEssEvents[0]).toEqual(oldEssEvents[0]);
      expect(nowJoyEvents[1]).toMatchObject({ revision: 2, purpose: 'joy', reason: 'create' });
      expect(nowEssEvents[1]).toMatchObject({ revision: 2, purpose: 'essentials', reason: 'create' });
    },
  );

  it('keeps a fresh purpose-bearing CSV expense at bill purpose revision 1', () => {
    const csv = csvOf('fresh-joy,2026-09-02,expense,10.00,餐饮,默认账户,,,false,joy');
    expect(service.importTransactionsCsv(csv).inserted).toBe(1);
    expect(
      db.prepare('SELECT financial_purpose, financial_purpose_revision FROM transactions WHERE id = ?').get('fresh-joy'),
    ).toEqual({ financial_purpose: 'joy', financial_purpose_revision: 1 });
    const events = billEvents('fresh-joy');
    expect(events).toHaveLength(1);
    expect(events[0]).toMatchObject({ revision: 1, purpose: 'joy', reason: 'create' });
  });

  it('continues bill-purpose revisions after a purged id with history is reimported without an override purpose', () => {
    for (const scenario of [
      { id: 'reused-bill-blank', purposeCell: '' },
      { id: 'reused-bill-growth', purposeCell: 'growth' },
    ]) {
      transactions.create(
        { type: 0, amountCents: 10_000, categoryId: FOOD, accountId: ACCOUNT, date: DAY, note: 'old joy', fundPurpose: 'joy' },
        scenario.id,
      );
      const oldEvents = billEvents(scenario.id);
      expect(oldEvents).toHaveLength(1);
      transactions.softDelete(scenario.id);
      transactions.purge(scenario.id);

      const csv = csvOf(
        `${scenario.id},2026-09-02,expense,10.00,餐饮,默认账户,reimported,,false,${scenario.purposeCell}`,
      );
      expect(service.importTransactionsCsv(csv).inserted).toBe(1);
      expect(
        db.prepare('SELECT financial_purpose, financial_purpose_revision FROM transactions WHERE id = ?').get(scenario.id),
      ).toEqual({ financial_purpose: null, financial_purpose_revision: 1 });

      // First later override from the DTO's revision baseline must not collied with old rev 1.
      writeBillPurposeOverride(db, {
        transactionId: scenario.id, purpose: 'essentials', expectedRevision: 1,
        reason: 'explicit-override', operationId: null, actorId: 'tester', now: Date.now(),
      });
      expect(
        db.prepare('SELECT financial_purpose, financial_purpose_revision FROM transactions WHERE id = ?').get(scenario.id),
      ).toEqual({ financial_purpose: 'essentials', financial_purpose_revision: 2 });
      const events = billEvents(scenario.id);
      expect(events).toHaveLength(2);
      expect(events[0]).toEqual(oldEvents[0]);
      expect(events[1]).toMatchObject({ revision: 2, purpose: 'essentials', reason: 'explicit-override' });
    }
  });
});

describe('review finding 14: tag pipe escaping round-trips without changing columns', () => {
  it('round-trips pipes, backslashes, multi-tags and quoted notes with BOM and 10 columns', () => {
    const tagList = ['A|B', '普通', '反斜\\杠', '混\\|合'];
    const note = '带"引号"和,逗号\n第二行';
    addTxn({ id: 'tag-roundtrip', note, tags: tagList, amountCents: 19_990 });

    const csv = service.exportTransactionsCsv();
    const bytes = Buffer.from(csv, 'utf8');
    expect([bytes[0], bytes[1], bytes[2]]).toEqual([0xef, 0xbb, 0xbf]);
    expect(csv.replace('\uFEFF', '').split('\n')[0]?.split(',')).toHaveLength(10);
    expect(csv).toContain('A\\|B');

    db.prepare('DELETE FROM transactions').run();
    expect(service.importTransactionsCsv(csv)).toEqual({ inserted: 1, skipped: 0, total: 1 });
    const row = db.prepare('SELECT note, tags_json, amount_cents FROM transactions WHERE id = ?').get('tag-roundtrip') as {
      note: string;
      tags_json: string;
      amount_cents: number;
    };
    expect(row.note).toBe(note);
    expect(row.amount_cents).toBe(19_990);
    expect(JSON.parse(row.tags_json)).toEqual(tagList);
  });

  it('still imports old files with unescaped pipe-separated tags', () => {
    const csv = csvOf('legacy-tags,2026-09-02,expense,10.00,餐饮,默认账户,旧文件,A|公司,false,');
    expect(service.importTransactionsCsv(csv).inserted).toBe(1);
    const row = db.prepare('SELECT tags_json FROM transactions WHERE id = ?').get('legacy-tags') as {
      tags_json: string;
    };
    expect(JSON.parse(row.tags_json)).toEqual(['A', '公司']);
  });
});
