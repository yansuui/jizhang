import Database from 'better-sqlite3';
import { randomUUID } from 'node:crypto';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { buildApp } from '../src/app.js';
import { loadConfig } from '../src/config.js';
import { SESSION_COOKIE } from '../src/plugins/auth.js';
import { AuthService } from '../src/services/auth-service.js';
import { initializeDatabase, type Db } from '../src/db/index.js';
import { MIGRATIONS, runMigrations } from '../src/db/migrate.js';
import { FinancialFundService } from '../src/services/financial-fund-service.js';
import { readFundSummary } from '../src/services/financial-fund-summary.js';
import { financialTransactionToken } from '../src/services/financial-purpose-store.js';
import { replaceFinancialRefundSplits } from '../src/services/financial-source-lifecycle.js';
import { ImportBatchService } from '../src/services/import-batch-service.js';
import { PortabilityService } from '../src/services/portability-service.js';
import { TransactionService } from '../src/services/transaction-service.js';

const NOW = Date.UTC(2026, 11, 10);
const ACCOUNT = 'builtin-default-account';
const REFUND = 'builtin-income-refund';
const RATIOS = { growth: 4000, reserve: 2000, essentials: 3000, joy: 1000 } as const;
const DEFAULT_TARGETS = { growth: 750, reserve: 450, essentials: 1500, joy: 300 };
const HEADER = '交易时间,交易类型,交易对方,商品,收/支,金额(元),支付方式,当前状态,交易单号,商户单号,备注';
const PLATFORM = Buffer.from(`${HEADER}\n2026-09-13 11:00:00,商户退款,商家,退款,收入,30.00,零钱,已退款,AUTO-REFUND,,/`, 'utf8');
let db: Db;
let transactions: TransactionService;
let funds: FinancialFundService;
let directory: string;
let app: Awaited<ReturnType<typeof buildApp>>;
let headers: Record<string, string>;

beforeEach(async () => {
  db = new Database(':memory:');
  initializeDatabase(db, null);
  transactions = new TransactionService(db, { now: () => NOW, actorId: 'user' });
  funds = new FinancialFundService(db, { now: () => NOW, serverTimeZone: 'UTC' });
  directory = mkdtempSync(join(tmpdir(), 'refund-auto-allocation-'));
  const config = loadConfig({ NODE_ENV: 'test', LOG_LEVEL: 'silent', JIZHANG_USERNAME: 'tester', JIZHANG_PASSWORD_HASH: 'unused', DATA_DIR: directory });
  const auth = new AuthService(db, { sessionTtlDays: config.sessionTtlDays, now: () => NOW });
  await auth.setPassword('tester', 'correct horse battery staple');
  app = buildApp({ config, db, authService: auth, secureCookies: false, now: () => NOW });
  await app.ready();
  const login = await app.inject({ method: 'POST', url: '/api/v1/auth/login', headers: { 'x-requested-with': 'fetch' }, payload: { username: 'tester', password: 'correct horse battery staple' } });
  const cookie = login.cookies.find((entry) => entry.name === SESSION_COOKIE);
  headers = { cookie: `${SESSION_COOKIE}=${cookie!.value}`, 'x-requested-with': 'fetch' };
});
afterEach(async () => { await app.close(); db.close(); rmSync(directory, { recursive: true, force: true }); });

function refund(amountCents = 3000, id: string = randomUUID(), operationId?: string) {
  return transactions.create({ type: 1, amountCents, categoryId: REFUND, accountId: ACCOUNT,
    date: NOW, isRefund: true, fundPurpose: null, ...(operationId === undefined ? {} : { operationId }) }, id);
}
function configure() {
  funds.updateConfig({ operationId: randomUUID(), expectedRevision: 0, ratiosBps: RATIOS, timeZone: 'UTC' }, 'user');
}
function revisions(id: string): number {
  return (db.prepare('SELECT COUNT(*) AS n FROM financial_fund_income_allocation_revisions WHERE transaction_id=?').get(id) as { n: number }).n;
}
function rawIncome(id: string, refundFlag = 1, deleted = 0) {
  db.prepare(`INSERT INTO transactions (id,type,amount_cents,category_id,account_id,date,note,tags_json,is_refund,deleted,updated_at)
    VALUES (?,1,3000,?,?,?,'kept','["tag"]',?,?,1)`).run(id, REFUND, ACCOUNT, NOW, refundFlag, deleted);
}

 describe('refund income automatically joins the four purposes', () => {
  it('returns the automatic allocation marker through the authenticated HTTP create route', async () => {
    const response = await app.inject({ method: 'POST', url: '/api/v1/transactions', headers, payload: {
      type: 1, amountCents: 3000, categoryId: REFUND, accountId: ACCOUNT, date: NOW, isRefund: true,
    } });
    expect(response.statusCode).toBe(201);
    expect(response.json()).toMatchObject({ isRefund: true, fundIncomeAllocated: true, fundPurpose: null });
  });

  it('allocates on save, exposes the bill marker, and keeps ordinary ledger totals and salary history', () => {
    const bill = refund();
    expect(bill.fundIncomeAllocated).toBe(true);
    expect(funds.getIncomeAllocation(bill.id).allocation?.targets).toEqual(DEFAULT_TARGETS);
    expect(readFundSummary(db, NOW)).toMatchObject({ balances: DEFAULT_TARGETS,
      coverage: { complete: true, unresolvedRefundCents: 0 }, totals: { funded: DEFAULT_TARGETS } });
    expect(transactions.dailySummary({ from: NOW, to: NOW + 86400000, timeZone: 'UTC' }).items[0]).toMatchObject({ incomeCents: 3000, expenseCents: 0 });
    expect(db.prepare('SELECT COUNT(*) AS n FROM salary_records').get()).toEqual({ n: 0 });
  });

  it('uses configured ratios and conserves a one-cent refund', () => {
    configure();
    const bill = refund();
    expect(funds.getIncomeAllocation(bill.id).allocation?.targets).toEqual({ growth: 1200, reserve: 600, essentials: 900, joy: 300 });
    const tiny = refund(1);
    expect(funds.getIncomeAllocation(tiny.id).allocation?.targets).toEqual({ growth: 1, reserve: 0, essentials: 0, joy: 0 });
  });

  it('replays a lost save and later manual allocation without another revision', () => {
    const id = randomUUID(); const operationId = randomUUID();
    const first = refund(3000, id, operationId);
    configure();
    expect(refund(3000, id, operationId)).toEqual(first);
    expect(revisions(id)).toBe(1);
    funds.allocateIncome({ transactionId: id, expectedFundConfigRevision: 1, operationId: randomUUID(),
      expectedTransactionToken: financialTransactionToken({ ...first, deleted: 0 }) }, 'user');
    expect(revisions(id)).toBe(1);
    expect(funds.getIncomeAllocation(id).allocation?.targets).toEqual(DEFAULT_TARGETS);
  });

  it('keeps frozen ratios across amount/account/date edits and leaves note edits as no-ops', () => {
    const first = refund(); configure();
    transactions.update(first.id, { note: 'edited', tags: ['edited'] });
    expect(revisions(first.id)).toBe(1);
    transactions.update(first.id, { amountCents: 6000, date: NOW - 86400000 });
    expect(revisions(first.id)).toBe(2);
    expect(funds.getIncomeAllocation(first.id).allocation?.targets).toEqual({ growth: 1500, reserve: 900, essentials: 3000, joy: 600 });
    expect(funds.getSummary().coverage.complete).toBe(true);
  });

  it('removes the allocation when a refund is changed back to ordinary income', () => {
    const bill = refund();
    expect(bill.fundIncomeAllocated).toBe(true);
    const ordinary = transactions.update(bill.id, { isRefund: false });
    expect(ordinary.fundIncomeAllocated).toBeUndefined();
    expect(funds.getSummary().balances).toEqual({ growth: 0, reserve: 0, essentials: 0, joy: 0 });
    expect(db.prepare("SELECT status FROM financial_fund_income_allocations WHERE transaction_id=?").get(bill.id)).toEqual({ status: 'invalidated' });
    configure();
    expect(transactions.update(bill.id, { isRefund: true }).fundIncomeAllocated).toBe(true);
    expect(funds.getSummary().balances).toEqual({ growth: 1200, reserve: 600, essentials: 900, joy: 300 });
    expect(revisions(bill.id)).toBe(2);
  });

  it.each(['purge', 'purgeAll'] as const)('never reuses a purged allocation after %s and same-ID import', (method) => {
    const bill = refund();
    transactions.softDelete(bill.id);
    if (method === 'purge') transactions.purge(bill.id); else transactions.purgeAll();
    configure();
    const recreated = refund(3000, bill.id);
    expect(recreated.fundIncomeAllocated).toBe(true);
    expect(funds.getSummary().balances).toEqual({ growth: 1200, reserve: 600, essentials: 900, joy: 300 });
    expect(revisions(bill.id)).toBe(2);
  });

  it('allocates a plain income converted to refund but leaves other ordinary income untouched', () => {
    const bill = transactions.create({ type: 1, amountCents: 3000, categoryId: REFUND, accountId: ACCOUNT, date: NOW });
    expect(bill.fundIncomeAllocated).toBeUndefined();
    expect(transactions.update(bill.id, { isRefund: true }).fundIncomeAllocated).toBe(true);
  });

  it('rolls back a refund and its allocation when configuration is invalid', () => {
    db.prepare("INSERT INTO financial_fund_config_revisions VALUES (1,'{}','UTC','user',?,?)").run(randomUUID(), NOW);
    expect(() => refund(3000, 'rolled-back', randomUUID())).toThrow();
    expect(db.prepare("SELECT id FROM transactions WHERE id='rolled-back'").get()).toBeUndefined();
    expect(revisions('rolled-back')).toBe(0);
  });

  it('does not replace an existing split-review decision when a historical refund is edited', () => {
    const original = transactions.create({ type: 0, amountCents: 10000, categoryId: 'builtin-expense-food', accountId: ACCOUNT, date: NOW });
    const historical = refund(3000, 'historical-review');
    db.prepare('DELETE FROM financial_fund_income_allocations WHERE transaction_id=?').run(historical.id);
    db.prepare('DELETE FROM financial_fund_income_allocation_revisions WHERE transaction_id=?').run(historical.id);
    replaceFinancialRefundSplits(db, { refundTxId: historical.id, splits: [{ originalTransactionId: original.id, amountCents: 3000 }],
      refundFacts: { amountCents: 3000, type: 1, isRefund: true },
      originalFacts: [{ transactionId: original.id, facts: { amountCents: 10000, type: 0, isRefund: false } }], operationId: null, now: NOW });
    transactions.softDelete(historical.id);
    transactions.restore(historical.id);

    const edited = transactions.update(historical.id, { note: 'review remains required' });
    expect(edited.fundIncomeAllocated).toBeUndefined();
    expect(funds.getIncomeAllocation(historical.id).allocation).toBeNull();
    expect(revisions(historical.id)).toBe(0);
    expect(db.prepare('SELECT status FROM financial_refund_split_sets WHERE refund_tx_id=? ORDER BY revision DESC LIMIT 1').get(historical.id))
      .toEqual({ status: 'invalidated' });
  });

  it('does not credit a refund twice through an original-purpose split', () => {
    const original = transactions.create({ type: 0, amountCents: 10000, categoryId: 'builtin-expense-food', accountId: ACCOUNT, date: NOW, fundPurpose: 'essentials' });
    const bill = refund();
    replaceFinancialRefundSplits(db, { refundTxId: bill.id, splits: [{ originalTransactionId: original.id, amountCents: 3000 }],
      refundFacts: { amountCents: 3000, type: 1, isRefund: true },
      originalFacts: [{ transactionId: original.id, facts: { amountCents: 10000, type: 0, isRefund: false } }], operationId: null, now: NOW });
    expect(funds.getSummary()).toMatchObject({ totals: { funded: DEFAULT_TARGETS, refunded: { essentials: 0 } }, balances: { essentials: -8500 } });
  });

  it('allows a new same-ID refund after a legacy split source was purged', () => {
    const original = transactions.create({ type: 0, amountCents: 10000, categoryId: 'builtin-expense-food', accountId: ACCOUNT, date: NOW });
    const old = refund(3000, 'reused-refund');
    replaceFinancialRefundSplits(db, { refundTxId: old.id, splits: [{ originalTransactionId: original.id, amountCents: 3000 }],
      refundFacts: { amountCents: 3000, type: 1, isRefund: true },
      originalFacts: [{ transactionId: original.id, facts: { amountCents: 10000, type: 0, isRefund: false } }], operationId: null, now: NOW });
    transactions.softDelete(old.id);
    transactions.purge(old.id);
    const recreated = refund(3000, old.id);
    expect(recreated.fundIncomeAllocated).toBe(true);
    expect(funds.getSummary().balances).toEqual(DEFAULT_TARGETS);
  });
  it('removes deleted and purged funding without inventing live allocation issues', () => {
    const bill = refund();
    transactions.softDelete(bill.id);
    expect(funds.getSummary()).toMatchObject({ balances: { growth: 0, reserve: 0, essentials: 0, joy: 0 }, coverage: { complete: true, issueCount: 0 } });
    transactions.restore(bill.id);
    expect(funds.getSummary().balances).toEqual(DEFAULT_TARGETS);
    expect(revisions(bill.id)).toBe(1);
    transactions.softDelete(bill.id); transactions.purge(bill.id);
    expect(funds.getSummary().coverage).toMatchObject({ complete: true, issueCount: 0 });
  });
});

describe('refund allocation at import commit', () => {
  function portability() { return new PortabilityService(db, { dataDir: directory, actorId: 'user' }); }

  it('allocates CSV refunds and keeps duplicate imports as no-ops', () => {
    const csv = 'id,date,type,amount,category,account,note,tags,isRefund\ncsv-refund,2026-09-13,income,30.00,退款,默认账户,refund,,true';
    expect(portability().importTransactionsCsv(csv).inserted).toBe(1);
    expect(transactions.getByIdOrThrow('csv-refund').fundIncomeAllocated).toBe(true);
    expect(funds.getSummary().balances).toEqual(DEFAULT_TARGETS);
    expect(portability().importTransactionsCsv(csv).inserted).toBe(0);
    expect(revisions('csv-refund')).toBe(1);
  });

  it('keeps platform preview read-only and allocates only the confirmed refund', () => {
    portability().importPlatformBills(PLATFORM.toString('utf8'), { dryRun: true });
    expect(db.prepare('SELECT COUNT(*) AS n FROM financial_fund_income_allocations').get()).toEqual({ n: 0 });
    expect(portability().importPlatformBills(PLATFORM.toString('utf8'), { dryRun: false }).inserted).toBe(1);
    expect(funds.getSummary().balances).toEqual(DEFAULT_TARGETS);
  });

  it('allocates merged confirmed refunds once and not during review', () => {
    const conversationId = 'refund-import';
    db.prepare("INSERT INTO assistant_conversations(id,title,created_at,updated_at) VALUES (?,'',1,1)").run(conversationId);
    const batches = new ImportBatchService({ db, dataDir: directory, now: () => NOW });
    const { batch } = batches.create(conversationId, { files: [{ fileName: 'refund.csv', source: 'wechat', bytes: PLATFORM }], analyse: false, clientRequestId: 'refund-import' });
    const item = db.prepare('SELECT item_id FROM assistant_import_batch_rows WHERE batch_id=?').get(batch.batchId) as { item_id: string };
    const current = batches.get(conversationId, batch.batchId);
    const review = batches.review(conversationId, batch.batchId, { version: current.version, analysisRevision: current.analysis.analysisRevision,
      viewRevision: current.viewRevision, selectedItemIds: [item.item_id], categoryAssignments: { [item.item_id]: { kind: 'existing', categoryId: REFUND } },
      noteOverrides: {}, approvedCategories: [], conflictDecisions: [] });
    expect(db.prepare('SELECT COUNT(*) AS n FROM financial_fund_income_allocations').get()).toEqual({ n: 0 });
    const request = { reviewToken: review.reviewToken, expectedVersion: current.version, files: [{ fileIndex: 0, bytes: PLATFORM }] };
    batches.confirm(conversationId, batch.batchId, request);
    expect(funds.getSummary().balances).toEqual(DEFAULT_TARGETS);
    batches.confirm(conversationId, batch.batchId, request);
    expect(db.prepare('SELECT COUNT(*) AS n FROM financial_fund_income_allocation_revisions').get()).toEqual({ n: 1 });
  });
});

describe('upgrade repairs only previously undecided refund income', () => {
  it('backfills once, preserves bill facts and prior split decisions, and excludes ordinary/deleted income', () => {
    db.close(); db = new Database(':memory:');
    runMigrations(db, null, MIGRATIONS.filter((entry) => entry.version <= 27));
    rawIncome('undecided'); rawIncome('ordinary', 0); rawIncome('deleted', 1, 1); rawIncome('reviewed');
    db.prepare("INSERT INTO financial_refund_split_sets(id,refund_tx_id,revision,status,splits_json,facts_json,operation_id,created_at,reason) VALUES ('set-reviewed','reviewed',1,'invalidated','[]','{}',NULL,1,'kept')").run();
    const before = db.prepare('SELECT * FROM transactions ORDER BY id').all();
    expect(runMigrations(db, null).applied).toContain(28);
    expect(new FinancialFundService(db).getIncomeAllocation('undecided').allocation?.targets).toEqual(DEFAULT_TARGETS);
    expect(db.prepare('SELECT transaction_id FROM financial_fund_income_allocations').all()).toEqual([{ transaction_id: 'undecided' }]);
    expect(db.prepare('SELECT * FROM transactions ORDER BY id').all()).toEqual(before);
    expect(runMigrations(db, null).applied).toEqual([]);
    expect(revisions('undecided')).toBe(1);
  });
});
