import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { isDeepStrictEqual } from 'node:util';
import { exchangeDay } from '@jizhang/shared';
import Database from 'better-sqlite3';
import { initializeDatabase, type Db } from './db/index.js';
import { MIGRATIONS, runMigrations } from './db/migrate.js';
import {
  CURRENCY_FOUNDATION,
  useProjectedCnyAmounts,
} from './db/migrations/035-currency-foundation.js';
import { AccountBalanceService } from './services/account-balance-service.js';
import { projectedCurrencyBalances } from './services/currency-balances.js';
import { listLedgerEntries, reviewDays } from './services/ledger-entries.js';
import { monthlyReportFacts } from './services/monthly-report-service.js';
import { NetAssetHistoryService } from './services/net-asset-history-service.js';
import { PortabilityService } from './services/portability-service.js';
import { StatsService } from './services/stats-service.js';

function requireMatch(before: unknown, after: unknown, area: string) {
  // Never include a ledger value, user, receipt or file path in diagnostics.
  if (!isDeepStrictEqual(before, after)) throw new Error('Currency rehearsal mismatch: ' + area);
}

function privateVersion(db: Db) {
  const invalid = db
    .prepare(
      `
    SELECT 1 FROM sqlite_schema WHERE name IN ('space_meta', 'identity_migrations')
  `,
    )
    .get();
  if (invalid || MIGRATIONS.at(-1)?.version !== 34)
    throw new Error('Expected a personal ledger at or before version 034');
  const rows = db.prepare('SELECT version, name FROM schema_migrations ORDER BY version').all() as {
    version: number;
    name: string;
  }[];
  if (
    !rows.length ||
    rows.some(
      (row, i) => row.version !== MIGRATIONS[i]?.version || row.name !== MIGRATIONS[i]?.name,
    )
  )
    throw new Error('Incomplete or unsupported personal ledger migration history');
  return rows.length;
}

function checkDatabase(db: Db) {
  requireMatch('ok', db.pragma('integrity_check', { simple: true }), 'database integrity');
  requireMatch([], db.pragma('foreign_key_check'), 'foreign keys');
}

/** Stream the original rows in lockstep, retaining SQLite integer precision and BLOBs. */
function compareRows(before: Db, after: Db) {
  const tables = (db: Db) =>
    db
      .prepare(
        `
    SELECT name FROM sqlite_schema WHERE type='table' AND name NOT GLOB 'sqlite_*' ORDER BY name
  `,
      )
      .pluck()
      .all() as string[];
  const names = tables(before);
  requireMatch(names, tables(after), 'source tables');
  let rows = 0;
  for (const table of names) {
    const quoted = '"' + table.replaceAll('"', '""') + '"';
    const where = table === 'schema_migrations' ? ' WHERE version <= 34' : '';
    const sql = 'SELECT rowid, * FROM main.' + quoted + where + ' ORDER BY rowid';
    const original = before.prepare(sql).safeIntegers().raw().iterate();
    const migrated = after.prepare(sql).safeIntegers().raw().iterate();
    for (const row of original) {
      requireMatch(row, migrated.next().value, 'source row');
      rows++;
    }
    requireMatch(true, migrated.next().done, 'source row count');
  }
  return { tables: names.length, rows };
}

function compareBalances(before: Db, after: Db, now: number) {
  const legacy = new AccountBalanceService(before).balances();
  requireMatch(legacy, new AccountBalanceService(after).balances(), 'account balances');
  const { accounts, sheet } = projectedCurrencyBalances(after, now);
  requireMatch(
    legacy.items.map((row) => [
      row.accountId,
      row.initialBalanceCents,
      row.incomeCents,
      row.expenseCents,
      row.salaryCents,
      row.adjustmentCents,
      row.loanPrincipalCents ?? 0,
      row.investmentCashCents ?? 0,
      row.transferInCents,
      row.transferOutCents,
      row.balanceCents,
    ]),
    accounts.map((row) => [
      row.accountId,
      row.opening.minor,
      row.income.minor,
      row.expense.minor,
      row.salary.minor,
      row.adjustment.minor,
      row.loan.minor,
      row.investment.minor,
      row.transferIn.minor,
      row.transferOut.minor,
      row.balance.minor,
    ]),
    'account movements',
  );
  requireMatch(
    [legacy.totalAssetsCents, legacy.totalLiabilitiesCents, legacy.totalBalanceCents],
    [sheet.assets?.minor, sheet.liabilities?.minor, sheet.net?.minor],
    'balance sheet',
  );
  return accounts.length;
}

function compareReports(before: Db, after: Db, now: number) {
  const check = (area: string, read: (db: Db) => unknown) =>
    requireMatch(read(before), read(after), area);
  const currentMonth = exchangeDay(now).slice(0, 7);
  const months = new Set([currentMonth]);
  const dates = before
    .prepare(
      `
    SELECT date FROM transactions UNION ALL SELECT date FROM salary_records
    UNION ALL SELECT date FROM transfers UNION ALL SELECT planned_date FROM recurring_occurrences
    UNION ALL SELECT recorded_at FROM account_reconciliation_adjustments
    UNION ALL SELECT reversed_at FROM account_reconciliation_adjustments WHERE reversed_at IS NOT NULL
    UNION ALL SELECT date FROM loans UNION ALL SELECT date FROM loan_repayments
    UNION ALL SELECT date FROM investment_events
  `,
    )
    .pluck()
    .iterate() as Iterable<number>;
  for (const date of dates) months.add(exchangeDay(date).slice(0, 7));
  const budgets = before
    .prepare("SELECT key FROM settings WHERE key GLOB 'monthly-budget:*'")
    .pluck()
    .all() as string[];
  for (const key of budgets) months.add(key.slice('monthly-budget:'.length));
  const years = new Set<string>();
  const options = { now: () => now };
  for (const month of months) {
    years.add(month.slice(0, 4));
    check('monthly report and calendar', (db) => {
      const report = monthlyReportFacts(db, now, { month });
      const stats = new StatsService(db, options).report({ kind: 'month', month });
      return [report, stats, reviewDays(db, report.window)];
    });
    if (month <= currentMonth)
      check('asset history', (db) =>
        new NetAssetHistoryService(db, options).get({ months: '1', endMonth: month }),
      );
  }
  for (const year of years)
    check('annual report', (db) => new StatsService(db, options).report({ kind: 'year', year }));
  // The entries revision includes every row in the range, even with a one-row page.
  check('ledger entries', (db) => listLedgerEntries(db, { limit: '1' }));
  const csv = [
    'exportTransactionsCsv',
    'exportTransfersCsv',
    'exportSalariesCsv',
    'exportRecurringCsv',
  ] as const;
  for (const method of csv)
    check(method, (db) => new PortabilityService(db, { ...options, dataDir: '' })[method]());
  return { months: months.size, years: years.size, csv: csv.length };
}

/**
 * Offline only. Open the supplied file read-only and take a consistent snapshot
 * including committed WAL frames. No temporary view or migration touches that file.
 * Older private ledgers first receive their normal upgrade on the temporary baseline.
 */
export async function rehearseCurrencyMigration(file: string, now = Date.now()) {
  const root = mkdtempSync(join(tmpdir(), 'jizhang-currency-'));
  const baselineFile = join(root, 'baseline.db');
  const candidateFile = join(root, 'candidate.db');
  try {
    const source = new Database(file, { readonly: true, fileMustExist: true });
    try {
      await source.backup(baselineFile);
    } finally {
      source.close();
    }
    const baseline = new Database(baselineFile, { fileMustExist: true });
    try {
      const sourceVersion = privateVersion(baseline);
      if (sourceVersion < 34) initializeDatabase(baseline, null);
      checkDatabase(baseline);
      await baseline.backup(candidateFile);
      baseline.pragma('query_only = ON');
      const copy = new Database(candidateFile, { fileMustExist: true });
      try {
        requireMatch([35], runMigrations(copy, null, [CURRENCY_FOUNDATION]).applied, 'migration');
      } finally {
        copy.close();
      }

      const reopened = new Database(candidateFile, { fileMustExist: true });
      try {
        requireMatch(
          [],
          runMigrations(reopened, null, [CURRENCY_FOUNDATION]).applied,
          'second open',
        );
        checkDatabase(reopened);
        const original = compareRows(baseline, reopened);
        const mapping = useProjectedCnyAmounts(reopened);
        reopened.pragma('query_only = ON');
        const accounts = compareBalances(baseline, reopened, now);
        const reports = compareReports(baseline, reopened, now);
        return {
          sourceVersion,
          baselineVersion: 34,
          candidateVersion: 35,
          ...original,
          ...mapping,
          accounts,
          ...reports,
        };
      } finally {
        reopened.close();
      }
    } finally {
      baseline.close();
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}
