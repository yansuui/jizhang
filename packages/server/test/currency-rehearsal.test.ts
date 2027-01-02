import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import Database from 'better-sqlite3';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { rehearseCurrencyMigration } from '../src/currency-rehearsal.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { MIGRATIONS, runMigrations } from '../src/db/migrate.js';
import {
  CURRENCY_FOUNDATION,
  verifyCurrencyMapping,
} from '../src/db/migrations/035-currency-foundation.js';
import { projectedCurrencyBalances } from '../src/services/currency-balances.js';

const now = Date.parse('2026-02-15T12:00:00+08:00');
const first = Date.parse('2026-01-31T23:59:59.999+08:00');
const a = 'builtin-default-account';
const candidate = [CURRENCY_FOUNDATION];
let directory: string;
let file: string;
let db: Db;

beforeEach(() => {
  directory = mkdtempSync(join(tmpdir(), 'currency-test-'));
  file = join(directory, 'ledger.db');
  db = new Database(file);
  db.pragma('journal_mode = WAL');
  db.pragma('wal_autocheckpoint = 0');
});

afterEach(() => {
  db.close();
  rmSync(directory, { recursive: true, force: true });
});

describe('isolated currency foundation', () => {
  it('reopens a fresh projection and never registers it for application startup', async () => {
    initializeDatabase(db, null);
    expect(MIGRATIONS.at(-1)?.version).toBe(34);
    const before = db.prepare('SELECT total_changes()').pluck().get();
    const result = await rehearseCurrencyMigration(file, now);
    expect(result).toMatchObject({
      sourceVersion: 34,
      baselineVersion: 34,
      candidateVersion: 35,
      mappedTables: 25,
      accounts: 1,
      months: 1,
      years: 1,
      csv: 4,
    });
    expect(db.prepare('SELECT total_changes()').pluck().get()).toBe(before);
    expect(
      db.prepare("SELECT name FROM sqlite_schema WHERE name GLOB 'currency_*'").get(),
    ).toBeUndefined();
    expect(initializeDatabase(db, null).migrations.applied).toEqual([]);
  });
});

function populate() {
  initializeDatabase(db, null);
  db.exec(`
    INSERT INTO accounts(id,name,type,initial_balance_cents,deleted,disabled,include_in_assets,updated_at) VALUES
       ('b','乙',1,-1,0,1,1,1),('c','丙',1,500,0,0,0,1),('d','丁',1,200,1,0,1,1);
    INSERT INTO salary_records(id,amount_cents,date,updated_at) VALUES ('pay',800000,${first},1);
    INSERT INTO budget_allocations(id,salary_record_id,date,allocations_json,updated_at)
      VALUES ('budget','pay',${first},'[{"categoryId":"builtin-expense-food","amountCents":10000}]',1);
    INSERT INTO transactions(id,type,amount_cents,category_id,account_id,date,is_refund,deleted,updated_at) VALUES
      ('x',0,6000,'builtin-expense-food','${a}',${first},0,0,1),
      ('y',0,4000,'builtin-expense-food','${a}',${first},0,0,1),
      ('r',1,3000,'builtin-income-refund','b',${first + 1},1,0,1),
      ('s',1,51,'builtin-income-salary','c',${first},0,0,1),
      ('old',0,20,'builtin-expense-food','d',${first},0,0,1),
      ('trash',0,200,'builtin-expense-food','b',${first + 1},0,1,1);
    INSERT INTO refund_links(id,refund_tx_id,original_tx_id,created_at,original_count)
      VALUES ('rx','r','x',1,2),('ry','r','y',1,2);
    INSERT INTO transfers(id,from_account_id,to_account_id,amount_cents,date,updated_at)
      VALUES ('move','${a}','b',1001,${first},1),('old-transfer','d','b',1,${first},1);
    INSERT INTO account_reconciliation_adjustments
      (id,account_id,book_balance_cents,actual_balance_cents,adjustment_cents,reason,recorded_at,reversed_at,updated_at)
      VALUES ('reversed','${a}',788999,788998,-1,'核对',${first},${first + 1},1),
             ('active','b',4001,3999,-2,'核对',${first + 2},NULL,1);
    INSERT INTO recurring_rules
      (id,name,type,amount_cents,category_id,account_id,frequency,anchor_date,next_due_date,updated_at)
      VALUES ('z','月费',0,123,'builtin-expense-food','${a}','monthly',${first},${first + 1},1),
             ('a','订阅',0,456,'builtin-expense-food','b','monthly',${first},${first + 1},1);
    INSERT INTO recurring_occurrences
      (id,rule_id,planned_date,status,type,amount_cents,category_id,account_id,updated_at)
      VALUES ('wait','z',${first + 1},'pending',0,123,'builtin-expense-food','${a}',1);
    INSERT INTO settings(key,value_json,updated_at) VALUES
      ('monthly-budget:2026-01','{"revision":1,"totalCents":9000,"categories":[{"categoryId":"builtin-expense-food","limitCents":8000}],"payDay":null}',1);
    INSERT INTO loans(id,direction,counterparty,account_id,principal_cents,date)
      VALUES ('loan','borrow','示例','${a}',500,${first});
    INSERT INTO loan_repayments(id,loan_id,revision,account_id,principal_cents,date)
      VALUES ('return','loan',1,'${a}',101,${first + 1});
    INSERT INTO investment_events(revision,account_id,name,date,kind,quantity_micros,amount_cents,fee_cents,price_cents)
      VALUES (1,'${a}','示例',${first},'buy',1000000,1200,1,0),
             (2,'${a}','示例',${first + 1},'quote',0,0,0,1300);
  `);
}

it('compares live WAL rows, reports, CSVs, historical links and a second rehearsal without touching the source', async () => {
  populate();
  const before = db.serialize();
  const result = await rehearseCurrencyMigration(file, now);
  expect(result).toMatchObject({ accounts: 3, months: 2, years: 1, csv: 4, amountColumns: 28 });
  expect(result.mappedRows).toBeGreaterThan(20);
  expect(await rehearseCurrencyMigration(file, now)).toEqual(result);
  expect(db.serialize().equals(before)).toBe(true);
  expect(db.prepare('SELECT MAX(version) FROM schema_migrations').pluck().get()).toBe(34);
});

it('replays the actual projected legs and positions without double counting the shared refund or pending rule', () => {
  populate();
  runMigrations(db, null, candidate);
  expect(
    db
      .prepare('SELECT id, currency, sent_minor, received_minor FROM currency_transfers WHERE id=?')
      .get('move'),
  ).toEqual({ id: 'move', currency: 'CNY', sent_minor: 1001, received_minor: 1001 });
  expect(
    db.prepare('SELECT amount_minor FROM currency_transactions WHERE deleted=1').pluck().get(),
  ).toBe(200);
  expect(db.prepare('SELECT COUNT(*) FROM currency_refund_links').pluck().get()).toBe(2);
  expect(db.prepare('SELECT amount_minor FROM currency_recurring_occurrences').pluck().get()).toBe(
    123,
  );
  const { accounts, sheet } = projectedCurrencyBalances(db, now);
  const account = (id: string) => accounts.find((row) => row.accountId === id);
  expect(account(a)).toMatchObject({
    salary: { minor: 800000 },
    transferOut: { minor: 1001 },
    expense: { minor: 10000 },
    loan: { minor: 399 },
    investment: { minor: -1201 },
    adjustment: { minor: 0 },
    balance: { currency: 'CNY', minor: 788197 },
  });
  expect(account('b')).toMatchObject({
    income: { minor: 3000 },
    transferIn: { minor: 1002 },
    adjustment: { minor: -2 },
    balance: { minor: 3999 },
  });
  expect(account('c')?.balance.minor).toBe(551);
  expect(account('d')).toBeUndefined();
  expect(sheet).toMatchObject({
    assets: { minor: 793496 },
    liabilities: { minor: 399 },
    net: { minor: 793097 },
    missing: {},
  });
  expect(sheet.items.every((item) => item.ref === null)).toBe(true);
});

it('upgrades only the isolated baseline for a ledger still at 021', async () => {
  runMigrations(db, null, MIGRATIONS.slice(0, 21));
  db.prepare(
    "INSERT INTO accounts(id,name,type,initial_balance_cents,updated_at) VALUES (?, '示例',0,-17,1)",
  ).run(a);
  db.prepare(
    `INSERT INTO transactions(id,type,amount_cents,category_id,account_id,date,updated_at)
    VALUES ('old',0,101,'builtin-expense-food',?,?,1)`,
  ).run(a, first);
  const before = db.serialize();
  await expect(rehearseCurrencyMigration(file, now)).resolves.toMatchObject({
    sourceVersion: 21,
    baselineVersion: 34,
    candidateVersion: 35,
    accounts: 1,
    months: 2,
  });
  expect(db.serialize().equals(before)).toBe(true);
  expect(db.prepare('SELECT MAX(version) FROM schema_migrations').pluck().get()).toBe(21);
});

it('rolls back all views and migration metadata when recording the candidate is interrupted', () => {
  populate();
  db.exec(`CREATE TEMP TRIGGER interrupt BEFORE INSERT ON schema_migrations WHEN NEW.version=35
    BEGIN SELECT RAISE(ABORT,'interrupted'); END`);
  expect(() => runMigrations(db, null, candidate)).toThrow('interrupted');
  expect(
    db.prepare("SELECT name FROM sqlite_schema WHERE name GLOB 'currency_*'").get(),
  ).toBeUndefined();
  expect(db.prepare('SELECT MAX(version) FROM schema_migrations').pluck().get()).toBe(34);
  db.exec('DROP TRIGGER interrupt');
  expect(runMigrations(db, null, candidate).applied).toEqual([35]);
  expect(runMigrations(db, null, candidate).applied).toEqual([]);
  expect(db.prepare('SELECT COUNT(*) FROM currency_transactions').pluck().get()).toBe(6);
});

it.each(['0.25', '9007199254740992', '-9007199254740992', "'invalid'"])(
  'rejects %s in deleted history without committing a new schema',
  async (unsafe) => {
    populate();
    db.exec(`UPDATE transactions SET amount_cents=${unsafe} WHERE id='trash'`);
    await expect(rehearseCurrencyMigration(file, now)).rejects.toThrow(
      'Currency projection differs',
    );
    expect(db.prepare('SELECT MAX(version) FROM schema_migrations').pluck().get()).toBe(34);
    expect(() => runMigrations(db, null, candidate)).toThrow('Currency projection differs');
    expect(
      db.prepare("SELECT name FROM sqlite_schema WHERE name GLOB 'currency_*'").get(),
    ).toBeUndefined();
  },
);

it('rejects the wrong currency, a missing row, or a one-cent change on either transfer leg', () => {
  populate();
  runMigrations(db, null, candidate);
  for (const [code, sent, received, where] of [
    ['USD', 'amount_cents', 'amount_cents', ''],
    ['CNY', 'amount_cents', 'amount_cents', "WHERE id <> 'move'"],
    ['CNY', 'amount_cents + 1', 'amount_cents', ''],
    ['CNY', 'amount_cents', 'amount_cents - 1', ''],
  ]) {
    db.exec(`DROP VIEW currency_transfers;
      CREATE VIEW currency_transfers AS SELECT rowid AS source_rowid, *, '${code}' AS currency,
        ${sent} AS sent_minor, ${received} AS received_minor FROM transfers ${where}`);
    expect(() => verifyCurrencyMapping(db)).toThrow('projection differs');
  }
});

it('refuses to skip a new money field, an incomplete or a future ledger schema', async () => {
  initializeDatabase(db, null);
  db.exec('ALTER TABLE accounts ADD COLUMN extra_cents INTEGER');
  await expect(rehearseCurrencyMigration(file, now)).rejects.toThrow(
    'Unexpected ledger amount column',
  );
  db.exec("INSERT INTO schema_migrations VALUES (35,'unrecognized',1)");
  await expect(rehearseCurrencyMigration(file, now)).rejects.toThrow('unsupported');
  db.exec('DELETE FROM schema_migrations WHERE version IN (15,35)');
  await expect(rehearseCurrencyMigration(file, now)).rejects.toThrow('Incomplete');
});

it('agrees to the last cent even when the intermediate CNY balance leaves the safe range', async () => {
  initializeDatabase(db, null);
  db.prepare('UPDATE accounts SET initial_balance_cents=? WHERE id=?').run(
    Number.MAX_SAFE_INTEGER,
    a,
  );
  db.prepare(
    `INSERT INTO transactions(id,type,amount_cents,category_id,account_id,date,updated_at)
     VALUES ('in',1,2,'builtin-income-salary',?,?,1), ('out',0,3,'builtin-expense-food',?,?,1)`,
  ).run(a, first, a, first);
  await expect(rehearseCurrencyMigration(file, now)).resolves.toMatchObject({ accounts: 1 });
  runMigrations(db, null, candidate);
  expect(projectedCurrencyBalances(db, now).sheet.net?.minor).toBe(Number.MAX_SAFE_INTEGER - 1);
});

it('refuses silent key replacement or REAL conversion even when every amount compares equal', () => {
  populate();
  runMigrations(db, null, candidate);
  for (const [key, cents] of [
    ["'different'", 'amount_cents'],
    ['id', 'CAST(amount_cents AS REAL)'],
  ]) {
    db.exec(`DROP VIEW currency_transactions;
      CREATE VIEW currency_transactions AS SELECT rowid AS source_rowid, ${key} AS id,
        'CNY' AS currency, ${cents} AS amount_minor FROM transactions`);
    expect(() => verifyCurrencyMapping(db)).toThrow('projection differs');
  }
});

it.each([
  ['UPDATE budget_allocations SET allocations_json=?', '[{"amountCents":9007199254740992}]'],
  ["UPDATE settings SET value_json=? WHERE key GLOB 'monthly-budget:*'", '{"totalCents":1.5}'],
  [
    "UPDATE settings SET value_json=? WHERE key GLOB 'monthly-budget:*'",
    '{"categories":[{"limitCents":"19"}]}',
  ],
])('rejects invalid snapshot amounts in %s', async (sql, value) => {
  populate();
  db.prepare(sql).run(value);
  await expect(rehearseCurrencyMigration(file, now)).rejects.toThrow('budget or allocation');
});
