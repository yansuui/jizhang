import type { Db } from '../db/index.js';
import { SalaryService, type SalaryDetailDto, type SalaryServiceOptions } from './salary-service.js';
import { TransactionService, type TransactionDto, ValidationError } from './transaction-service.js';
import { FinancialSourceChangedError } from './financial-errors.js';
import { canonicalFinancialPayload, requireFinancialOperationId, runFinancialOperation } from './financial-operation-store.js';
import { allocateIncome, invalidateIncomeAllocation } from './financial-fund-income-allocation.js';
import { financialTransactionToken } from './financial-purpose-store.js';
import { salaryCategoryIds } from './salary-classification.js';

export function salaryCorrectionSnapshot(salary: SalaryDetailDto) {
  return { amountCents: salary.amountCents, date: salary.date, accountId: salary.accountId,
    note: salary.note, updatedAt: salary.updatedAt, grantId: salary.fundGrant?.grantId ?? null,
    grantRevision: salary.fundGrant?.revision ?? null };
}

/** An explicit type correction replaces a money source atomically; it never posts it twice. */
export class SalaryCorrectionService {
  constructor(private readonly db: Db, private readonly options: SalaryServiceOptions = {}) {}

  correct(id: string, input: Record<string, unknown>, actorId: string): TransactionDto {
    const operationId = requireFinancialOperationId(input['operationId']);
    const now = this.options.now?.() ?? Date.now();
    return runFinancialOperation(this.db, { operationId, actorId, method: 'POST',
      resource: `/api/v1/salaries/${id}/correction`, canonicalPayload: input, now }, () => {
      const allowed = ['operationId', 'expectedSalary', 'type', 'amountCents', 'date', 'accountId',
        'categoryId', 'note', 'tags', 'isRefund', 'refundLinkedTxIds', 'fundPurpose'];
      if (Object.keys(input).some((key) => !allowed.includes(key))) throw new ValidationError('Unknown correction field.');
      const salaries = new SalaryService(this.db, this.options);
      const current = salaries.getByIdOrThrow(id);
      if (typeof input['expectedSalary'] !== 'object' || input['expectedSalary'] === null || Array.isArray(input['expectedSalary'])) {
        throw new ValidationError('expectedSalary is required.');
      }
      if (canonicalFinancialPayload(input['expectedSalary']) !== canonicalFinancialPayload(salaryCorrectionSnapshot(current))) {
        throw new FinancialSourceChangedError('原工资或分配已变化，请返回详情刷新后再更正。');
      }
      if (input['type'] !== 1 || input['amountCents'] !== current.amountCents ||
          input['date'] !== current.date || input['accountId'] !== current.accountId ||
          (input['fundPurpose'] !== undefined && input['fundPurpose'] !== null)) {
        throw new ValidationError('更正类型时请保留原金额、日期和到账账户，已有分配会一并保留。');
      }
      if (typeof input['isRefund'] !== 'boolean' || typeof input['categoryId'] !== 'string' ||
          salaryCategoryIds(this.db).has(input['categoryId'])) {
        throw new ValidationError('请选择普通收入或退款分类。');
      }
      if (input['isRefund'] && (!Array.isArray(input['refundLinkedTxIds']) || input['refundLinkedTxIds'].length === 0)) {
        throw new ValidationError('请至少关联一笔原支出后再更正为退款。');
      }
      const grant = current.fundGrant;
      if (grant === undefined && this.db.prepare('SELECT 1 FROM financial_fund_grant_sources WHERE salary_id=?').get(id) !== undefined) {
        throw new FinancialSourceChangedError('原分配记录不完整，请先核对来源。');
      }
      if (grant !== undefined) {
        const owner = this.db.prepare('SELECT origin_kind FROM financial_fund_grants WHERE id=?').get(grant.grantId) as { origin_kind: string } | undefined;
        const members = this.db.prepare('SELECT COUNT(*) AS n FROM financial_fund_grant_sources WHERE grant_id=?').get(grant.grantId) as { n: number };
        if (owner?.origin_kind !== 'salary' || members.n !== 1 || grant.status !== 'active' || grant.sourceAmountCents !== current.amountCents) {
          throw new FinancialSourceChangedError('这笔收入属于历史合并分配或待核对分配，请先核对整组来源。');
        }
      }
      const transactions = new TransactionService(this.db, { ...this.options, actorId });
      const created = transactions.create({ type: 1, amountCents: current.amountCents, date: current.date,
        accountId: current.accountId, categoryId: input['categoryId'], note: input['note'] ?? current.note,
        tags: input['tags'], isRefund: input['isRefund'], refundLinkedTxIds: input['refundLinkedTxIds'], fundPurpose: null });
      if (grant !== undefined) {
        // Refund creation may have allocated at today's ratios. Replace it inside this same
        // transaction with the original confirmed ratios before any reader can observe it.
        invalidateIncomeAllocation(this.db, created.id, now);
        allocateIncome(this.db, { transactionId: created.id,
          expectedTransactionToken: financialTransactionToken({ ...created, isRefund: created.isRefund ? 1 : 0, deleted: 0 }),
          expectedFundConfigRevision: 0, operationId, actorId, now, reason: 'salary-correction' }, grant.ratiosBps, 0);
      }
      if (grant !== undefined) {
        this.db.prepare("UPDATE financial_fund_grants SET status='deleted' WHERE id=?").run(grant.grantId);
        this.db.prepare("UPDATE financial_fund_grant_sources SET status='deleted' WHERE salary_id=?").run(id);
      }
      this.db.prepare('UPDATE salary_records SET deleted=1,updated_at=? WHERE id=?').run(now, id);
      this.db.prepare('UPDATE budget_allocations SET deleted=1,updated_at=? WHERE salary_record_id=?').run(now, id);
      return { statusCode: 201, response: transactions.getByIdOrThrow(created.id) };
    }).response;
  }
}
