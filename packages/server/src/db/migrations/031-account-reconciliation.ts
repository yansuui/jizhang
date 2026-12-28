/** Account personalization and traceable balance reconciliation records. */
export const MIGRATION_031_ACCOUNT_RECONCILIATION = `
  ALTER TABLE accounts ADD COLUMN is_default_payment INTEGER NOT NULL DEFAULT 0 CHECK (is_default_payment IN (0, 1));
  ALTER TABLE accounts ADD COLUMN icon TEXT NOT NULL DEFAULT '';
  ALTER TABLE accounts ADD COLUMN color INTEGER NOT NULL DEFAULT 0;
  ALTER TABLE accounts ADD COLUMN include_in_assets INTEGER NOT NULL DEFAULT 1 CHECK (include_in_assets IN (0, 1));

  CREATE UNIQUE INDEX accounts_one_default_payment
    ON accounts(is_default_payment)
    WHERE is_default_payment = 1 AND deleted = 0;

  UPDATE accounts
     SET is_default_payment = 1
   WHERE id = 'builtin-default-account' AND deleted = 0
     AND NOT EXISTS (SELECT 1 FROM accounts WHERE is_default_payment = 1 AND deleted = 0);

  CREATE TABLE account_reconciliation_adjustments (
    id                    TEXT PRIMARY KEY,
    account_id            TEXT NOT NULL,
    book_balance_cents    INTEGER NOT NULL,
    actual_balance_cents  INTEGER NOT NULL,
    adjustment_cents      INTEGER NOT NULL,
    reason                TEXT NOT NULL,
    recorded_at           INTEGER NOT NULL,
    reversed_at           INTEGER,
    reversal_reason       TEXT,
    updated_at            INTEGER NOT NULL
  );
  CREATE INDEX account_reconciliation_account
    ON account_reconciliation_adjustments(account_id, reversed_at, recorded_at DESC);
`;
