// Run after building shared with pnpm --filter @jizhang/server exec tsx test/benchmark/ledger-entries-bench.ts
import assert from 'node:assert/strict';
import { performance } from 'node:perf_hooks';
import Database from 'better-sqlite3';
import { initializeDatabase } from '../../src/db/index.js';
import { listLedgerEntries } from '../../src/services/ledger-entries.js';

// Measure the service alone, using the same 50-row page and a fresh private ledger at each size.
function measure(count: number) {
  const db = new Database(':memory:');
  try {
    initializeDatabase(db, null);
    const insert = db.prepare(`
      INSERT INTO transactions (id, date, updated_at, type, amount_cents, account_id, category_id)
      VALUES (?, ?, ?, 0, 100, 'builtin-default-account', 'builtin-expense-food')
    `);
    db.transaction(() => {
      for (let i = 0; i < count; i++) {
        const date = Date.UTC(2026, 0, 1) + i * 60_000;
        insert.run(String(i), date, date);
      }
    })();

    const limit = 50;
    // Compare the entire ledger to [Jan 1, Feb 1) in Shanghai.
    const januaryEnd = Date.UTC(2026, 1, 1, -8);
    const januaryCount = Math.min(count, (januaryEnd - Date.UTC(2026, 0, 1)) / 60_000);
    run('all', count, {});
    run('month', januaryCount, { from: String(Date.UTC(2026, 0, 1, -8)), to: String(januaryEnd) });

    function run(scope: string, matched: number, range: Record<string, string>) {
      // A fresh scope is cold. Measure seven distinct subsequent pages separately from
      // the repeated-position benchmark, and compare their rows to one combined read.
      const start = performance.now();
      const first = listLedgerEntries(db, { ...range, limit: String(limit) });
      const firstMs = performance.now() - start;
      const revision = first.revision;
      const collected = [...first.items];
      const sequence = Array.from({ length: 7 }, (_, index) => {
        const offset = (index + 1) * limit;
        const begin = performance.now();
        const page = listLedgerEntries(db, { ...range, limit: String(limit), offset: String(offset) });
        const elapsed = performance.now() - begin;
        assert.equal(page.revision, revision);
        assert.equal(page.total, matched);
        assert.deepEqual(page.summary, first.summary);
        collected.push(...page.items);
        return elapsed;
      }).sort((a, b) => a - b);
      assert.deepEqual(collected, listLedgerEntries(db, { ...range, limit: String(limit * 8) }).items);
      console.log({ count, scope, firstMs: firstMs.toFixed(1), nextSevenMedianMs: sequence[3]!.toFixed(1) });

      for (const offset of [0, limit, matched - limit]) {
        const query = { ...range, limit: String(limit), offset: String(offset) };
        const warmup = listLedgerEntries(db, query);
        assert.equal(warmup.total, matched);
        assert.equal(warmup.summary.expenseCents, matched * 100);
        assert.equal(warmup.items.length, limit);
        assert.equal(warmup.items[0]?.id, String(matched - offset - 1));
        assert.equal(warmup.revision, revision);

        const times = Array.from({ length: 7 }, () => {
          const start = performance.now();
          const page = listLedgerEntries(db, query);
          const elapsed = performance.now() - start;
          assert.deepEqual(page, warmup);
          return elapsed;
        }).sort((a, b) => a - b);
        console.log({ count, scope, offset, medianMs: times[3]!.toFixed(1) });
      }
    }
  } finally {
    db.close();
  }
}

for (const count of [1_000, 10_000, 50_000]) measure(count);
