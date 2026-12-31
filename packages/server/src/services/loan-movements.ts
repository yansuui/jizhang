import { loanMovement, loanPositions, type LoanDirection, type LoanPrincipal } from '@jizhang/shared';
import type { Db } from '../db/index.js';

/** Project the same principal facts for the balance sheet, history and card statements.
 * The two synthetic positions never enter the accounts or transfers tables.
 */
export function readLoanMovements(db: Db) {
  const rows = db.prepare(`
    SELECT direction, account_id AS accountId, principal_cents AS principalCents, date, 0 AS repayment FROM loans
    UNION ALL
    SELECT l.direction, r.account_id, r.principal_cents, r.date, 1
      FROM loan_repayments r JOIN loans l ON l.id = r.loan_id WHERE r.principal_cents > 0
  `).iterate() as Iterable<LoanPrincipal & { direction: LoanDirection; repayment: number }>;
  const directions = new Set<LoanDirection>();
  const movements = [];
  for (const row of rows) {
    directions.add(row.direction);
    movements.push(loanMovement(row, row.repayment === 1));
  }
  return { movements, positions: [...directions].sort().map(direction => loanPositions[direction]) };
}
