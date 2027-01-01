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
    let revision: string | undefined;
    for (const offset of [0, count - limit]) {
      const query = { limit: String(limit), offset: String(offset) };
      const warmup = listLedgerEntries(db, query);
      assert.equal(warmup.total, count);
      assert.equal(warmup.summary.expenseCents, count * 100);
      assert.equal(warmup.items.length, limit);
      assert.equal(warmup.items[0]?.id, String(count - offset - 1));
      revision ??= warmup.revision;
      assert.equal(warmup.revision, revision);

      const times = Array.from({ length: 7 }, () => {
        const start = performance.now();
        const page = listLedgerEntries(db, query);
        const elapsed = performance.now() - start;
        assert.deepEqual(page, warmup);
        return elapsed;
      }).sort((a, b) => a - b);
      console.log({ count, offset, medianMs: times[3]!.toFixed(1) });
    }
  } finally {
    db.close();
  }
}

for (const count of [1_000, 10_000, 50_000]) measure(count);
