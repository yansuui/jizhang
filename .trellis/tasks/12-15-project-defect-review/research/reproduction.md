# Ledger reproduction notes

These examples are review evidence. All SQLite databases exist only in memory. Each block starts with a new synthetic ledger. The server probes use the existing dependencies in `packages/server`. Run the JavaScript block as a single UTF-8 module via `node --import tsx --input-type=module` from that directory after building shared. The numbers in comments refer to the [review](review.md). The printed IDs are generated per run. Cases 09 and 10 model the Swift predicate and request in JavaScript, with no iOS execution.

## Android time conversion

On JDK 17 with the compiled Android debug classes, Kotlin standard library and the test JSON library on the JShell classpath, the helper produced `1794672000000` from `1794738600000`. Only the note changed in the draft. The module below replays the resulting payload with the reporting clock fixed at noon in Shanghai.

~~~java
import com.yansuu1.jizhang.ui.*;
import org.json.*;
import java.time.*;
java.util.TimeZone.setDefault(java.util.TimeZone.getTimeZone("Asia/Shanghai"));
long original = Instant.parse("2026-11-15T10:30:00Z").toEpochMilli();
System.out.println("Before="+original+" after="+FormatKt.parseDateInput(FormatKt.dateInput(original)));
var tx = new JSONObject().put("type",0).put("amountCents",10000).put("accountId","builtin-default-account").put("categoryId","builtin-expense-food").put("date",original).put("note","original");
var editor = TransactionEditorHelper.INSTANCE;
var d = editor.draftFromTransaction(tx);
var edited = d.copy(d.getType(),d.getAmountText(),d.getCategoryId(),d.getAccountId(),d.getDateText(),"edited",d.getTagsText(),d.getRefundLinks(),d.isRefund(),d.getFinancialPurpose());
System.out.println(editor.buildPayload(edited));
System.out.println(java.net.URLEncoder.encode("New York", "UTF-8"));
~~~

## Isolated server examples

~~~js
import Database from 'better-sqlite3';
import { initializeDatabase } from './src/db/index.ts';
import { TransactionService } from './src/services/transaction-service.ts';
import { AccountBalanceService } from './src/services/account-balance-service.ts';
import { MasterDataService } from './src/services/master-data-service.ts';
import { PortabilityService } from './src/services/portability-service.ts';
import { FinancialFundService } from './src/services/financial-fund-service.ts';
import { readFundSummary } from './src/services/financial-fund-summary.ts';
import { financialTransactionToken } from './src/services/financial-purpose-store.ts';
import { StatsService } from './src/services/stats-service.ts';
import Fastify from 'fastify';
import { registerMasterDataRoutes } from './src/routes/master-data.ts';
import { resolveStatsWindow } from '@jizhang/shared';
import { SalaryService } from './src/services/salary-service.ts';

const now = () => Date.UTC(2026, 11, 10, 4),
  date = Date.UTC(2026, 11, 8, 4);
const base = {
  type: 0,
  amountCents: 10000,
  categoryId: 'builtin-expense-food',
  accountId: 'builtin-default-account',
  date,
};
const inc = { ...base, type: 1, categoryId: 'builtin-income-other' };
function fixture() {
  const db = new Database(':memory:');
  initializeDatabase(db, null);
  const options = { now, actorId: 'tester', dataDir: ':memory:', serverTimeZone: 'Asia/Shanghai' };
  const tx = new TransactionService(db, options),
    md = new MasterDataService(db, options);
  const port = new PortabilityService(db, options),
    balances = () => new AccountBalanceService(db).balances().items.map((a) => [a.type, a.balanceCents]);
  const summary = () => readFundSummary(db, now());
  const fund = new FinancialFundService(db, options);
  return { db, tx, md, port, balances, summary, fund };
}

// 01, 14. Unchanged CSV, ambiguous references and a tag with a literal pipe.
{
  const { db, tx, md, port, balances } = fixture();
  const first = md.createAccount({ name: 'Card', type: 1 }),
    second = md.createAccount({ name: 'Card', type: 2 });
  const other = md.createCategory({ name: '餐饮', type: 1 });
  const t = tx.create({ ...inc, accountId: second.id, categoryId: other.id, tags: ['A|B'] });
  const csv = port.exportTransactionsCsv();
  console.log('before', balances(), csv);
  tx.softDelete(t.id);
  tx.purge(t.id);
  console.log('import', port.importTransactionsCsv(csv), 'after', balances());
  const r = tx.getById(t.id);
  console.log('imported', {
    account: r.accountId === first.id ? 'first' : 'second',
    cat: r.categoryId,
    categoryType: md.getCategory(r.categoryId).type,
    transactionType: r.type,
    tags: r.tags,
  });
  db.close();
}

// 08. Type change of an expense that has already been refunded.
{
  const { db, tx } = fixture();
  const a = tx.create(base);
  const r = tx.create({ ...inc, isRefund: true, amountCents: 3000, refundLinkedTxIds: [a.id] });
  tx.update(a.id, { type: 1, categoryId: inc.categoryId });
  console.log(
    'linked original type',
    tx.getById(a.id).type,
    'refund references original',
    tx.getById(r.id).refundLinkedTxIds.includes(a.id),
  );
  try {
    tx.update(r.id, { note: 'edit', refundLinkedTxIds: [a.id] });
  } catch (e) {
    console.log('re-save', e.message);
  }
  db.close();
}

// 07. Allocation following a partial edit.
{
  const { db, tx, summary, fund } = fixture();
  const i = tx.create(inc);
  fund.allocateIncome(
    {
      operationId: crypto.randomUUID(),
      transactionId: i.id,
      expectedTransactionToken: financialTransactionToken({ ...i, deleted: 0, isRefund: 0 }),
      expectedFundConfigRevision: 0,
    },
    'tester',
  );
  console.log('funded before', tx.getById(i.id).fundIncomeAllocated, summary().totals.funded);
  tx.update(i.id, { amountCents: 20000 });
  console.log(
    'after',
    tx.getById(i.id).fundIncomeAllocated,
    tx.list().items[0].fundIncomeAllocated,
    summary().totals.funded,
    summary().coverage,
  );
  db.close();
}

// 11. Old name reuse after a flat rename.
{
  const { db, tx, md } = fixture();
  tx.create({ ...base, tags: ['原名'] });
  md.renameTag('原名', '新名');
  tx.create({ ...base, tags: ['原名'] });
  console.log('reuse after rename', { hierarchy: md.listTagHierarchy(), legacy: md.listTags() });
  db.close();
}

// 11. Hierarchy rename of a tag in use.
{
  const { db, tx, md } = fixture();
  const t = tx.create({ ...base, tags: ['差旅'] });
  const tag = md.listTagHierarchy()[0];
  md.updateTag(tag.id, { name: '出差' });
  console.log('hierarchy rename', {
    hierarchy: md.listTagHierarchy(),
    legacy: md.listTags(),
    bill: tx.getById(t.id).tags,
    found: tx.list({ tagId: tag.id }).total,
  });
  db.close();
}

// 12. Exact tag IDs, case and a double quote.
{
  const { db, tx, md } = fixture();
  tx.create({ ...base, tags: ['A"B', 'work'], amountCents: 4100 });
  tx.create({ ...base, tags: ['WORK'], amountCents: 1700 });
  console.log(
    'tag filter',
    md
      .listTagHierarchy()
      .map((t) => [
        t.name,
        t.count,
        tx.list({ tagId: t.id }).total,
        tx.list({ tag: t.name }).total,
        tx.dailySummary({ from: date - 1, to: date + 1, timeZone: 'Asia/Shanghai', tagId: t.id })
          .items[0]?.expenseCents,
      ]),
  );
  db.close();
}

// 07. Guarded edit and explicit reallocation.
{
  const { db, tx, md, summary, fund } = fixture();
  const i = tx.create({ ...inc, fundPurpose: null, operationId: crypto.randomUUID() });
  const token = (t) => financialTransactionToken({ ...t, deleted: 0 });
  const allocate = (t) =>
    fund.allocateIncome(
      {
        operationId: crypto.randomUUID(),
        transactionId: t.id,
        expectedTransactionToken: token(t),
        expectedFundConfigRevision: 0,
      },
      'tester',
    );
  allocate(i);
  const x = tx.getById(i.id);
  const changed = tx.update(i.id, {
    ...inc,
    fundPurpose: null,
    operationId: crypto.randomUUID(),
    expectedFundPurposeRevision: x.fundPurposeRevision,
    expectedTransactionToken: token(x),
    isRefund: false,
    refundLinkedTxIds: [],
    tags: [],
    amountCents: 20000,
  });
  console.log(
    'guarded edit',
    changed.fundIncomeAllocated,
    summary().totals.funded,
    summary().coverage.issueCount,
    summary().coverage.unassignedTransactionCents,
  );
  allocate(changed);
  console.log('after explicit reallocation', summary().totals.funded, summary().coverage.issueCount);
  db.close();
}

// Control. Gross spending, refund income and derived account balance.
{
  const { db, tx, balances } = fixture();
  const stats = new StatsService(db, { now });
  const exp = tx.create(base);
  const r = tx.create({ ...inc, amountCents: 3000, isRefund: true, refundLinkedTxIds: [exp.id] });
  console.log(
    'gross control',
    stats.categoryShare(date - 1, date + 1),
    tx.dailySummary({ from: date - 1, to: date + 1, timeZone: 'Asia/Shanghai' }),
    balances(),
  );
  db.close();
}

// 06. Exercise the tag route without binding a network port.
{
  const { db, tx, md } = fixture();
  const app = Fastify({ logger: false });
  await app.register(registerMasterDataRoutes, { db, now });
  await app.ready();
  const a = tx.create({ ...base, tags: ['New York', '折扣50%'] });
  const b = tx.create({ ...base, tags: ['New+York'] });

  for (const tag of ['New York', '折扣50%']) {
    const path = encodeURIComponent(tag).replaceAll('%20', '+');
    const r = await app.inject({ method: 'DELETE', url: '/api/v1/tags/' + path });
    console.log(tag, path, r.statusCode, r.json(), tx.getById(a.id).tags, tx.getById(b.id).tags);
  }
  await app.close();
  db.close();
}

// 05. Reimport the same CSV after purging each kind of purpose.
for (const purpose of ['joy', 'essentials', 'growth']) {
  const { db, tx, md, port, summary } = fixture();
  const t = tx.create({ ...base, fundPurpose: purpose });
  const csv = port.exportTransactionsCsv();
  tx.softDelete(t.id);
  tx.purge(t.id);
  try {
    const result = port.importTransactionsCsv(csv);
    console.log('re-import purpose', purpose, result, tx.getById(t.id).fundPurpose);
  } catch (e) {
    console.log('re-import purpose', purpose, e.message);
  }
  db.close();
}

// 02. Restore a previously unassigned CSV after assigning a purpose and purging.
for (const purgeMode of ['purge', 'purgeAll']) {
  const { db, tx, md, port, summary } = fixture();
  const t = tx.create({ ...base });
  const csv = port.exportTransactionsCsv();
  tx.update(t.id, {
    fundPurpose: 'growth',
    operationId: crypto.randomUUID(),
    expectedTransactionToken: financialTransactionToken({ ...t, deleted: 0 }),
    expectedFundPurposeRevision: 0,
  });
  tx.softDelete(t.id);
  if (purgeMode === 'purge') tx.purge(t.id);
  else tx.purgeAll();
  const result = port.importTransactionsCsv(csv);
  console.log(
    'old CSV',
    csv,
    purgeMode,
    result,
    tx.getById(t.id).fundPurpose,
    summary().balances,
    summary().coverage.unassignedTransactionCount,
  );
  db.close();
}

// 03. Android JVM output replayed in a 30-day window.
{
  const { db, tx } = fixture();
  const w = resolveStatsWindow('last30', null, Date.parse('2026-12-15T12:00:00+08:00'), 'Asia/Shanghai');
  const stats = new StatsService(db, { now });
  const exp = tx.create({ ...base, note: 'original', date: 1794738600000 });
  const before = stats.categoryShare(w.from, w.to).expenseCents;
  const edited = tx.update(exp.id, {
    date: 1794672000000,
    accountId: 'builtin-default-account',
    note: 'edited',
    amountCents: 10000,
    refundLinkedTxIds: [],
    isRefund: false,
    type: 0,
    categoryId: 'builtin-expense-food',
    tags: [],
  });
  console.log(
    'Android note change',
    w,
    exp.date,
    edited.date,
    before,
    stats.categoryShare(w.from, w.to).expenseCents,
  );
  db.close();
}

// 10. Server behavior for the observed iOS editor payload.
{
  const { db, tx } = fixture();
  const i = tx.create(inc);
  const r = tx.update(i.id, {
    ...inc,
    categoryId: 'builtin-income-refund',
    isRefund: true,
    tags: [],
    refundLinkedTxIds: [],
    fundPurpose: null,
    operationId: crypto.randomUUID(),
    expectedTransactionToken: financialTransactionToken({ ...i, deleted: 0 }),
    expectedFundPurposeRevision: 0,
  });
  console.log('iOS edit to refund', r.isRefund, r.refundLinkedTxIds, r.fundIncomeAllocated);
  db.close();
}

// 05. The import fails atomically.
{
  const { db, tx, port } = fixture();
  const a = tx.create({ ...base, fundPurpose: 'joy' });
  const b = tx.create({ ...base, date: date - 100 });
  const csv = port.exportTransactionsCsv();
  tx.softDelete(a.id);
  tx.softDelete(b.id);
  tx.purgeAll();
  try {
    port.importTransactionsCsv(csv);
  } catch (e) {
    console.log('atomic re-import', e.message, 'rows after', tx.list().total);
  }
  db.close();
}

// 09, 04. Reapply the Swift predicate to real DTOs and try a new Android salary.
{
  const { db, tx, summary, fund } = fixture();
  const i = tx.create(inc);
  tx.create(base);
  fund.allocateIncome(
    {
      operationId: crypto.randomUUID(),
      transactionId: i.id,
      expectedTransactionToken: financialTransactionToken({ ...i, deleted: 0 }),
      expectedFundConfigRevision: 0,
    },
    'tester',
  );
  const rows = tx.list().items;
  console.log(
    'server pending',
    summary().coverage.unassignedTransactionCount,
    'Swift predicate',
    rows
      .filter((x) => !x.isRefund && x.fundPurpose == null)
      .map((x) => ({
        type: x.type,
        fundIncomeAllocated: x.fundIncomeAllocated,
        fundPurpose: x.fundPurpose,
      })),
  );
  const salary = new SalaryService(db, { now });
  try {
    salary.create(
      {
        date,
        amountCents: 1000000,
        accountId: base.accountId,
        templateId: 'builtin-default-template',
        operationId: crypto.randomUUID(),
        note: '',
      },
      { actorId: 'tester' },
    );
  } catch (e) {
    console.log(
      'Android payload',
      e.statusCode,
      e.code,
      db.prepare('select count(*) as n from salary_records').get(),
    );
  }
  db.close();
}
~~~
