/** A plan changes statement timing only. Its principal already exists in transactions.
 * A match consumes part of an existing transfer, without posting a second transfer. */
export const MIGRATION_033_INSTALLMENTS = `
CREATE TABLE installment_plans (
  id TEXT PRIMARY KEY NOT NULL,
  purchase_id TEXT NOT NULL REFERENCES transactions(id),
  periods INTEGER NOT NULL CHECK(periods BETWEEN 2 AND 60),
  fee_cents INTEGER NOT NULL CHECK(fee_cents >= 0),
  created_at INTEGER NOT NULL
);
CREATE UNIQUE INDEX installment_purchase ON installment_plans(purchase_id);

CREATE TABLE installment_payments (
  plan_id TEXT NOT NULL REFERENCES installment_plans(id) ON DELETE CASCADE,
  revision INTEGER NOT NULL CHECK(revision > 0),
  transfer_id TEXT NOT NULL REFERENCES transfers(id),
  principal_cents INTEGER NOT NULL CHECK(principal_cents > 0),
  fee_transaction_id TEXT UNIQUE REFERENCES transactions(id),
  PRIMARY KEY(plan_id, revision)
);
CREATE INDEX installment_transfer ON installment_payments(transfer_id);

CREATE VIEW installment_bills AS
  SELECT purchase_id AS bill_id, id AS plan_id FROM installment_plans
  UNION ALL
  SELECT fee_transaction_id, plan_id FROM installment_payments WHERE fee_transaction_id IS NOT NULL;

CREATE TRIGGER preserve_installment_bill BEFORE UPDATE OF
  deleted, account_id, amount_cents, date, type, is_refund ON transactions
WHEN EXISTS (SELECT 1 FROM installment_bills WHERE bill_id = OLD.id)
 AND (NEW.deleted <> OLD.deleted OR NEW.account_id <> OLD.account_id OR NEW.amount_cents <> OLD.amount_cents
   OR NEW.date <> OLD.date OR NEW.type <> OLD.type OR NEW.is_refund <> OLD.is_refund)
BEGIN
  SELECT RAISE(ABORT, 'Cancel installment plan before changing a linked bill');
END;

CREATE TRIGGER preserve_installment_transfer BEFORE UPDATE OF
  deleted, from_account_id, to_account_id, amount_cents, date ON transfers
WHEN EXISTS (SELECT 1 FROM installment_payments WHERE transfer_id = OLD.id)
 AND (NEW.deleted <> OLD.deleted OR NEW.from_account_id <> OLD.from_account_id
   OR NEW.to_account_id <> OLD.to_account_id OR NEW.amount_cents <> OLD.amount_cents OR NEW.date <> OLD.date)
BEGIN
  SELECT RAISE(ABORT, 'Cancel installment plan before changing a linked transfer');
END;
`;
