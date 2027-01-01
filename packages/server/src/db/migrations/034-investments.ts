/** Immutable personal ledger facts. Cash, cost basis and market value are derived at read time. */
export const MIGRATION_034_INVESTMENTS = `
CREATE TABLE investment_events (
  revision INTEGER PRIMARY KEY CHECK (revision > 0),
  account_id TEXT NOT NULL REFERENCES accounts(id),
  name TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 80),
  date INTEGER NOT NULL CHECK (date > 0),
  kind TEXT NOT NULL CHECK (kind IN ('buy','sell','dividend','quote')),
  quantity_micros INTEGER NOT NULL CHECK (quantity_micros BETWEEN 0 AND 9007199254740991),
  amount_cents INTEGER NOT NULL CHECK (amount_cents BETWEEN 0 AND 9007199254740991),
  fee_cents INTEGER NOT NULL CHECK (fee_cents BETWEEN 0 AND 9007199254740991),
  price_cents INTEGER NOT NULL CHECK (price_cents BETWEEN 0 AND 9007199254740991),
  CHECK (
    (kind IN ('buy','sell') AND quantity_micros > 0 AND amount_cents > 0 AND price_cents = 0
      AND (kind = 'buy' OR fee_cents <= amount_cents)) OR
    (kind = 'dividend' AND quantity_micros = 0 AND amount_cents > 0 AND price_cents = 0 AND fee_cents = 0) OR
    (kind = 'quote' AND quantity_micros = 0 AND amount_cents = 0 AND fee_cents = 0)
  )
) STRICT;
CREATE INDEX investment_account_history ON investment_events(account_id, name, date, revision);
`;
