/** Principal lives only here. Interest is a single, linked ordinary bill. */
export const MIGRATION_032_LOANS = `
CREATE TABLE loans (
  id TEXT PRIMARY KEY NOT NULL,
  direction TEXT NOT NULL CHECK(direction IN ('borrow', 'lend')),
  counterparty TEXT NOT NULL,
  account_id TEXT NOT NULL REFERENCES accounts(id),
  principal_cents INTEGER NOT NULL CHECK(principal_cents > 0),
  date INTEGER NOT NULL,
  due_day TEXT
);
CREATE TABLE loan_repayments (
  id TEXT PRIMARY KEY NOT NULL,
  loan_id TEXT NOT NULL REFERENCES loans(id),
  revision INTEGER NOT NULL CHECK(revision > 0),
  account_id TEXT NOT NULL REFERENCES accounts(id),
  principal_cents INTEGER NOT NULL CHECK(principal_cents >= 0),
  date INTEGER NOT NULL,
  interest_transaction_id TEXT UNIQUE REFERENCES transactions(id),
  CHECK(principal_cents > 0 OR interest_transaction_id IS NOT NULL),
  UNIQUE(loan_id, revision)
);

-- Protect the linked economic facts even for bulk writers outside TransactionService.
CREATE TRIGGER preserve_loan_interest BEFORE UPDATE OF
    deleted, account_id, amount_cents, date, type, is_refund, category_id ON transactions
WHEN EXISTS (SELECT 1 FROM loan_repayments WHERE interest_transaction_id = OLD.id)
  AND (NEW.deleted <> OLD.deleted OR NEW.account_id <> OLD.account_id OR NEW.amount_cents <> OLD.amount_cents
    OR NEW.date <> OLD.date OR NEW.type <> OLD.type OR NEW.is_refund <> OLD.is_refund OR NEW.category_id <> OLD.category_id)
BEGIN
  SELECT RAISE(ABORT, 'Linked loan interest cannot be changed independently');
END;
`;
