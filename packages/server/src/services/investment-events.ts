import { computeInvestments, holdingAccountId, type InvestmentEvent } from '@jizhang/shared';
import type { Db } from '../db/index.js';

export function readInvestments(db: Db) {
  // Shared space v1/v2 has the 033 base. Never treat a missing private table as an empty portfolio.
  if (db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='space_meta'").get()) {
    return { items: [], holdings: [], revision: 0 };
  }
  const events = db
    .prepare(
      `
    SELECT revision, account_id AS accountId, name, date, kind, quantity_micros AS quantityMicros,
           amount_cents AS amountCents, fee_cents AS feeCents, price_cents AS priceCents
      FROM investment_events ORDER BY revision
  `,
    )
    .all() as InvestmentEvent[];
  const items = computeInvestments(events);
  const accountIds = new Set(items.map((item) => item.accountId));
  const holdings = [...accountIds].map((accountId) => ({
    accountId,
    id: holdingAccountId(accountId),
  }));
  return { items, holdings, revision: events.at(-1)?.revision ?? 0 };
}
