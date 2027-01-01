import { createHash } from 'node:crypto';
import { budgetSuggestions, type BudgetSuggestionInput } from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { FinancialGoalsService } from './financial-goals-service.js';
import { requireFinancialOperationId, runFinancialOperation } from './financial-operation-store.js';
import { FixedExpenseService } from './fixed-expense-service.js';
import { MonthlyBudgetService } from './monthly-budget-service.js';
import { safeCents } from './report-totals.js';
import { ConflictError, ValidationError } from './transaction-errors.js';

type Fields = Record<string, unknown>;

function validate(condition: unknown): asserts condition {
  if (!condition) throw new ValidationError('请核对预算建议和确认字段。');
}

function current(condition: unknown): asserts condition {
  if (!condition) throw new ConflictError('账号、预算或建议依据已变化，请重新核对。');
}

function calculate(input: BudgetSuggestionInput) {
  try {
    return budgetSuggestions(input);
  } catch (error) {
    if (error instanceof RangeError) throw new ValidationError(error.message);
    throw error;
  }
}

export class BudgetSuggestionService {
  constructor(
    private readonly db: Db,
    private readonly userId: string,
    private readonly now = Date.now,
  ) {}

  read() {
    return this.db.transaction(() => {
      const time = this.now();
      const clock = () => time;
      const { budget, commitments, history } = new FixedExpenseService(
        this.db,
        this.userId,
        clock,
      ).withBudget();
      const { savings } = new FinancialGoalsService(this.db, {
        now: clock,
        actorId: this.userId,
      }).view();
      const { month, payDay, usedCents, totalCents, revision: budgetRevision } = budget;
      const categories = budget.categories.map(({ categoryId, name, limitCents }) => ({
        categoryId,
        name,
        limitCents,
      }));
      const categoryTotalCents = categories.reduce(
        (sum, item) => safeCents(sum + item.limitCents),
        0,
      );

      const sources = {
        month,
        usedCents,
        categoryTotalCents,
        history: history.map(({ month, netExpenseCents, incomeExcludingRefundsCents }) => ({
          month,
          expenseCents: netExpenseCents,
          incomeExcludingRefundsCents,
        })),
        fixed: commitments,
      };
      const facts = {
        userId: this.userId,
        budgetRevision,
        totalCents,
        payDay,
        categories,
        ...sources,
        ...calculate({
          ...sources,
          savings: savings && {
            dueDay: savings.dueDay,
            gapCents: savings.gapCents,
            overdue: savings.daysLeft < 0,
          },
        }),
      };
      const revision = createHash('sha256').update(JSON.stringify(facts)).digest('hex');
      // A new day alone does not change the amounts. An overdue goal does change the facts above.
      const asOfDay = new Date(time + 8 * 3_600_000).toISOString().slice(0, 10);
      return { ...facts, revision, asOfDay };
    })();
  }

  confirmed({ expectedUserId, month, revision, ...rest }: Fields) {
    validate(
      typeof expectedUserId === 'string' &&
        typeof month === 'string' &&
        typeof revision === 'string' &&
        !Object.keys(rest).length,
    );
    current(expectedUserId === this.userId);
    const page = this.read();
    current(month === page.month && revision === page.revision);
    validate(page.options.length);
    return page;
  }

  apply(body: unknown) {
    validate(body && typeof body === 'object' && !Array.isArray(body));
    const input = body as Fields;
    const operationId = requireFinancialOperationId(input.operationId);
    return runFinancialOperation(
      this.db,
      {
        operationId,
        actorId: this.userId,
        method: 'PUT',
        resource: '/api/v1/budget/suggestions',
        canonicalPayload: input,
        now: this.now(),
      },
      () => {
        const {
          operationId: _id,
          expectedRevision,
          categoryTotalCents,
          totalCents,
          choice,
          ...scope
        } = input;
        validate(choice === 'mean' || choice === 'median');
        validate(
          [expectedRevision, categoryTotalCents, totalCents].every(
            (n) => typeof n === 'number' && Number.isSafeInteger(n) && n >= 0,
          ),
        );
        const page = this.confirmed(scope);
        const option = page.options.find((item) => item.choice === choice);
        current(
          expectedRevision === page.budgetRevision &&
            categoryTotalCents === page.categoryTotalCents &&
            option &&
            totalCents === option.totalCents &&
            option.totalCents >= page.categoryTotalCents,
        );
        validate(!page.budgetRevision || totalCents !== page.totalCents);
        // Reuse the manual editor's leaf-category, sum and CAS checks under the receipt's write lock.
        const saved = new MonthlyBudgetService(this.db, { now: this.now }).save({
          month: page.month,
          expectedRevision,
          totalCents,
          payDay: page.payDay,
          categories: page.categories.map(({ categoryId, limitCents }) => ({
            categoryId,
            limitCents,
          })),
        });
        return { statusCode: 200, response: { request: input, revision: saved.revision } };
      },
    ).response;
  }
}
