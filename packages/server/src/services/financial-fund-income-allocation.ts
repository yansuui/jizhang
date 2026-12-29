/**
 * 非工资收入的四用途分配。
 *
 * 工资按比例拆分的前提是 `salary_records` + `financial_fund_grants`;普通收入与退款只是
 * `transactions` 里的一行,过去只能带单一用途,退款则回补原支出用途。这里为**一笔收入
 * 交易**保存"按确认当时比例拆成四份"的决定,它是交易自己的事实,不是工资:
 *
 * - 不写 `salary_records`,因此不会出现在工资记录 / `/salaries`;
 * - 计入汇总的 `funded`,与工资分配的展示口径一致;
 * - 一旦确认,汇总不再把它当作"未归类收入",退款也不再回补原支出用途(避免同一笔钱
 *   既按比例分四份、又抵掉原支出)。
 *
 * 与 grant 一样,确认时冻结比例与四项目标金额;之后修改默认比例不会重算历史记录。
 */
import {
  allocateFundIncomeCents,
  validateFinancialRatiosBps,
  type FundAmounts,
  type FundRatiosBps,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import {
  FinancialInvalidError,
  FinancialNotFoundError,
  FinancialRevisionConflictError,
  FinancialSourceChangedError,
} from './financial-errors.js';
import { requireSafeInteger } from './financial-planning-types.js';
import { requireFinancialOperationId } from './financial-operation-store.js';
import { financialTransactionToken } from './financial-purpose-store.js';
import { writeFundPurpose } from './financial-fund-purpose-store.js';

export interface FundIncomeAllocationView {
  readonly transactionId: string;
  readonly revision: number;
  readonly amountCents: number;
  readonly ratiosBps: FundRatiosBps;
  readonly targets: FundAmounts;
  readonly createdAt: number;
}

export interface FundIncomeAllocationResponse {
  readonly contractVersion: 1;
  readonly allocation: FundIncomeAllocationView;
}

interface AllocationRow {
  readonly transaction_id: string;
  readonly revision: number;
  readonly source_token: string;
  readonly amount_cents: number;
  readonly ratios_json: string;
  readonly targets_json: string;
  readonly status: string;
  readonly created_at: number;
}

interface IncomeTransactionRow {
  readonly id: string;
  readonly type: number;
  readonly amount_cents: number;
  readonly category_id: string;
  readonly account_id: string;
  readonly date: number;
  readonly is_refund: number;
  readonly deleted: number;
}

export const INCOME_ALLOCATION_RESOURCE = '/api/v1/financial-funds/income-allocations';

function transactionToken(row: IncomeTransactionRow): string {
  return financialTransactionToken({
    id: row.id,
    type: row.type,
    amountCents: row.amount_cents,
    categoryId: row.category_id,
    date: row.date,
    isRefund: row.is_refund,
    deleted: row.deleted,
    accountId: row.account_id,
  });
}

export interface IncomeAllocationSourceFields {
  readonly id: unknown;
  readonly type: unknown;
  readonly amount_cents: unknown;
  readonly category_id: unknown;
  readonly account_id: unknown;
  readonly date: unknown;
  readonly is_refund: unknown;
  readonly deleted: unknown;
}

export interface StoredIncomeAllocationFields {
  readonly revision: unknown;
  readonly source_token: unknown;
  readonly amount_cents: unknown;
  readonly ratios_json: unknown;
  readonly targets_json: unknown;
}

/**
 * Validity of a stored active income allocation against its live transaction source.
 *
 * Shared by `readFundSummary` and the bill DTO so both projections agree: the source token
 * covers amount, type, category, date, account, refund flag and deletion; notes and tags
 * are deliberately absent. Returns the frozen target amounts only when every stored fact
 * is readable and matches the current source; otherwise the decision is stale.
 */
export function incomeAllocationTargetsForSource(
  stored: StoredIncomeAllocationFields,
  source: IncomeAllocationSourceFields,
): FundAmounts | null {
  try {
    const id = source.id;
    const type = source.type;
    const amountCents = source.amount_cents;
    const categoryId = source.category_id;
    const accountId = source.account_id;
    const date = source.date;
    const isRefund = source.is_refund;
    const deleted = source.deleted;
    if (typeof id !== 'string' || id.length === 0) return null;
    if (type !== 1 || deleted !== 0) return null;
    if (typeof amountCents !== 'number' || !Number.isSafeInteger(amountCents) || amountCents <= 0) return null;
    if (typeof categoryId !== 'string' || typeof accountId !== 'string') return null;
    if (typeof date !== 'number' || !Number.isFinite(date)) return null;
    if (isRefund !== 0 && isRefund !== 1) return null;
    if (typeof stored.revision !== 'number' || !Number.isSafeInteger(stored.revision) || stored.revision <= 0) return null;
    if (typeof stored.amount_cents !== 'number' || !Number.isSafeInteger(stored.amount_cents) || stored.amount_cents <= 0) return null;
    if (stored.amount_cents !== amountCents) return null;
    if (typeof stored.source_token !== 'string' || typeof stored.ratios_json !== 'string' || typeof stored.targets_json !== 'string') return null;
    const token = transactionToken({
      id: id as string,
      type: type as number,
      amount_cents: amountCents as number,
      category_id: categoryId as string,
      account_id: accountId as string,
      date: date as number,
      is_refund: isRefund as number,
      deleted: deleted as number,
    });
    if (token !== stored.source_token) return null;
    const ratios = validateFinancialRatiosBps(JSON.parse(stored.ratios_json) as unknown);
    const expected = allocateFundIncomeCents(stored.amount_cents, ratios);
    const decodedTargets = JSON.parse(stored.targets_json) as unknown;
    if (decodedTargets === null || typeof decodedTargets !== 'object' || Array.isArray(decodedTargets)) return null;
    const targets = decodedTargets as Record<string, unknown>;
    for (const purpose of ['growth', 'reserve', 'essentials', 'joy'] as const) {
      if (targets[purpose] !== expected[purpose]) return null;
    }
    return expected;
  } catch {
    return null;
  }
}

function view(row: AllocationRow): FundIncomeAllocationView {
  const ratios = validateFinancialRatiosBps(JSON.parse(row.ratios_json) as unknown);
  const expected = allocateFundIncomeCents(row.amount_cents, ratios);
  const stored = JSON.parse(row.targets_json) as Record<string, unknown>;
  for (const purpose of ['growth', 'reserve', 'essentials', 'joy'] as const) {
    if (stored[purpose] !== expected[purpose]) throw new FinancialInvalidError('Stored allocation targets are invalid.');
  }
  return {
    transactionId: row.transaction_id,
    revision: row.revision,
    amountCents: row.amount_cents,
    ratiosBps: ratios,
    targets: expected,
    createdAt: row.created_at,
  };
}

/** Immutable read of one allocation; `undefined` when the income was never confirmed. */
export function readIncomeAllocation(db: Db, transactionId: string): FundIncomeAllocationView | undefined {
  const row = db
    .prepare(`SELECT transaction_id,revision,source_token,amount_cents,ratios_json,targets_json,status,created_at
      FROM financial_fund_income_allocations WHERE transaction_id=? AND status='active'`)
    .get(transactionId) as AllocationRow | undefined;
  if (row === undefined) return undefined;
  try {
    return view(row);
  } catch {
    throw new FinancialInvalidError('The saved income allocation cannot be read.');
  }
}

export interface AllocateIncomeInput {
  readonly transactionId: string;
  readonly expectedTransactionToken: string;
  readonly expectedFundConfigRevision: number;
  readonly operationId: string | null;
  readonly actorId: string | null;
  readonly now: number;
  readonly reason?: 'income-allocation' | 'refund-auto-allocation' | 'refund-auto-backfill' | 'salary-correction';
}

/**
 * Confirms (or reconfirms) the ratio split for one income transaction.
 *
 * A retry that finds an existing allocation for the same source token is a no-op: the
 * stored decision is returned, so a lost response cannot double-allocate.
 */
export function allocateIncome(
  db: Db,
  input: AllocateIncomeInput,
  currentRatios: FundRatiosBps,
  currentRevision: number,
): FundIncomeAllocationResponse {
  if (!Number.isSafeInteger(input.now) || input.now < 0) throw new FinancialInvalidError('Invalid allocation time.');
  const reason = input.reason ?? 'income-allocation';
  if (input.actorId !== null && !input.actorId.trim()) throw new FinancialInvalidError('Invalid actor.');
  if (reason === 'income-allocation' && (input.actorId === null || input.operationId === null)) {
    throw new FinancialInvalidError('Manual allocation requires an actor and operation.');
  }
  if (currentRevision !== input.expectedFundConfigRevision) {
    throw new FinancialRevisionConflictError('The fund configuration changed. Reload it before allocating.');
  }
  const ratios = validateFinancialRatiosBps(currentRatios);
  const row = db
    .prepare('SELECT id,type,amount_cents,category_id,account_id,date,is_refund,deleted FROM transactions WHERE id=?')
    .get(input.transactionId) as IncomeTransactionRow | undefined;
  if (row === undefined || row.deleted !== 0) throw new FinancialNotFoundError('Income transaction not found.');
  if (row.type !== 1) throw new FinancialInvalidError('Only income can be allocated across the four purposes.');
  if (transactionToken(row) !== input.expectedTransactionToken) {
    throw new FinancialSourceChangedError('The income changed since it was loaded. Reload and retry.');
  }
  if (!Number.isSafeInteger(row.amount_cents) || row.amount_cents <= 0 ||
      row.amount_cents > Number.MAX_SAFE_INTEGER) {
    throw new FinancialInvalidError('The income amount cannot be allocated.');
  }

  const existing = db
    .prepare(`SELECT transaction_id,revision,source_token,amount_cents,ratios_json,targets_json,status,created_at
      FROM financial_fund_income_allocations WHERE transaction_id=?`)
    .get(input.transactionId) as AllocationRow | undefined;
  if (existing !== undefined && existing.status === 'active' && existing.source_token === input.expectedTransactionToken) {
    return { contractVersion: 1, allocation: view(existing) };
  }

  const targets = allocateFundIncomeCents(row.amount_cents, ratios);
  const revision = (existing?.revision ?? 0) + 1;
  if (!Number.isSafeInteger(revision) || revision < 1) throw new FinancialInvalidError('Allocation revision is exhausted.');
  db.prepare(`INSERT INTO financial_fund_income_allocations
    (transaction_id,revision,source_token,amount_cents,ratios_json,targets_json,status,created_at,updated_at)
    VALUES (?,?,?,?,?,?,'active',?,?) ON CONFLICT(transaction_id) DO UPDATE SET
    revision=excluded.revision,source_token=excluded.source_token,amount_cents=excluded.amount_cents,
    ratios_json=excluded.ratios_json,targets_json=excluded.targets_json,status='active',updated_at=excluded.updated_at`)
    .run(input.transactionId, revision, input.expectedTransactionToken, row.amount_cents,
      JSON.stringify(ratios), JSON.stringify(targets), input.now, input.now);
  db.prepare(`INSERT INTO financial_fund_income_allocation_revisions
    (transaction_id,revision,amount_cents,ratios_json,targets_json,source_token,actor_id,operation_id,created_at,reason)
    VALUES (?,?,?,?,?,?,?,?,?,?)`)
    .run(input.transactionId, revision, row.amount_cents, JSON.stringify(ratios), JSON.stringify(targets),
      input.expectedTransactionToken, input.actorId, input.operationId, input.now, reason);
  // A single-purpose assignment would contradict the split; clear it (audited) so the bill
  // no longer reports one purpose while the balance is split across four.
  writeFundPurpose(db, input.transactionId, null, input.actorId, input.operationId, input.now, false);
  return {
    contractVersion: 1,
    allocation: {
      transactionId: input.transactionId,
      revision,
      amountCents: row.amount_cents,
      ratiosBps: ratios,
      targets,
      createdAt: input.now,
    },
  };
}

export function invalidateIncomeAllocation(db: Db, transactionId: string, now: number): void {
  if (!Number.isSafeInteger(now) || now < 0) throw new FinancialInvalidError('Invalid allocation time.');
  db.prepare(`UPDATE financial_fund_income_allocations SET status='invalidated', updated_at=?
    WHERE transaction_id=? AND status='active'`).run(now, transactionId);
}

/** Validates the HTTP body before the replayable operation runs. */
export function parseAllocateIncomeBody(raw: unknown): {
  transactionId: string;
  expectedTransactionToken: string;
  expectedFundConfigRevision: number;
  operationId: string;
} {
  if (raw === null || typeof raw !== 'object' || Array.isArray(raw)) {
    throw new FinancialInvalidError('The request body must be an object.');
  }
  const body = raw as Record<string, unknown>;
  const known = ['operationId', 'transactionId', 'expectedTransactionToken', 'expectedFundConfigRevision'];
  if (Object.keys(body).some((key) => !known.includes(key))) {
    throw new FinancialInvalidError('Unknown allocation field.');
  }
  const transactionId = body['transactionId'];
  if (typeof transactionId !== 'string' || !transactionId.trim()) {
    throw new FinancialInvalidError('transactionId is required.');
  }
  const expectedTransactionToken = body['expectedTransactionToken'];
  if (typeof expectedTransactionToken !== 'string' || !expectedTransactionToken.trim()) {
    throw new FinancialInvalidError('expectedTransactionToken is required.');
  }
  return {
    transactionId: transactionId.trim(),
    expectedTransactionToken: expectedTransactionToken.trim(),
    expectedFundConfigRevision: requireSafeInteger(body['expectedFundConfigRevision'], 'expectedFundConfigRevision', 0),
    operationId: requireFinancialOperationId(body['operationId']),
  };
}
