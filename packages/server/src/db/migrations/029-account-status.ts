/** Disabled accounts keep their balances, history and recurring configuration. */
export const MIGRATION_029_ACCOUNT_STATUS = `
  ALTER TABLE accounts ADD COLUMN disabled INTEGER NOT NULL DEFAULT 0 CHECK (disabled IN (0, 1));
`;
