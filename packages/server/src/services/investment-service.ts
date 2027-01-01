import {
  ACCOUNT_TYPE_CREDIT_CARD,
  investmentTotals,
  requireInvestmentEvent,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { AccountBalanceService } from './account-balance-service.js';
import { requireFinancialOperationId, runFinancialOperation } from './financial-operation-store.js';
import { readInvestments } from './investment-events.js';
import { ConflictError, ValidationError } from './transaction-errors.js';

const fields = new Set([
  'operationId',
  'expectedUserId',
  'expectedRevision',
  'expectedAccountUpdatedAt',
  'accountId',
  'name',
  'date',
  'kind',
  'quantityMicros',
  'amountCents',
  'feeCents',
  'priceCents',
]);

function check(ok: unknown): asserts ok {
  if (!ok) throw new ValidationError('请核对投资记录的标的、日期、金额和份额。');
}

function checked<T>(read: () => T) {
  try {
    return read();
  } catch (error) {
    if (error instanceof RangeError) throw new ValidationError(error.message);
    throw error;
  }
}

export class InvestmentService {
  constructor(
    private readonly db: Db,
    private readonly actorId: string,
    private readonly now = Date.now,
  ) {}

  list() {
    return checked(() =>
      this.db.transaction(() => {
        const calculatedAt = this.now();
        const { items, revision } = readInvestments(this.db);
        const accounts = this.db
          .prepare(
            `
        SELECT id, name, updated_at AS updatedAt, disabled, include_in_assets AS includeInAssets
          FROM accounts WHERE deleted=0 AND type<>? ORDER BY is_default_payment DESC, sort_order, name, id
      `,
          )
          .all(ACCOUNT_TYPE_CREDIT_CARD) as {
          id: string;
          name: string;
          updatedAt: number;
          disabled: number;
          includeInAssets: number;
        }[];
        return {
          userId: this.actorId,
          calculatedAt,
          revision,
          accounts: accounts.map((row) => ({
            ...row,
            disabled: !!row.disabled,
            includeInAssets: !!row.includeInAssets,
          })),
          items,
          ...investmentTotals(items),
        };
      })(),
    );
  }

  post(body: unknown) {
    check(body && typeof body === 'object' && !Array.isArray(body));
    const input = body as Record<string, unknown>;
    const operationId = requireFinancialOperationId(input.operationId);
    const now = this.now();
    return checked(
      () =>
        runFinancialOperation(
          this.db,
          {
            operationId,
            actorId: this.actorId,
            method: 'POST',
            resource: '/api/v1/investments',
            canonicalPayload: input,
            now,
          },
          () => {
            check(Object.keys(input).every((key) => fields.has(key)));
            const {
              accountId,
              name,
              date,
              kind,
              quantityMicros,
              amountCents,
              feeCents,
              priceCents,
              expectedRevision,
              expectedAccountUpdatedAt,
            } = input;
            check(
              typeof accountId === 'string' && accountId.length && accountId === accountId.trim(),
            );
            check(
              typeof name === 'string' &&
                name.trim() === name &&
                name.normalize() === name &&
                name.length &&
                name.length <= 80 &&
                !/[\p{Cc}\p{Cs}]/u.test(name),
            );
            check(kind === 'buy' || kind === 'sell' || kind === 'dividend' || kind === 'quote');
            check(typeof date === 'number' && date >= Date.UTC(2000, 0, 1) && date <= now);
            check(
              typeof quantityMicros === 'number' &&
                typeof amountCents === 'number' &&
                typeof feeCents === 'number' &&
                typeof priceCents === 'number',
            );
            check(
              Number.isSafeInteger(expectedRevision) &&
                Number.isSafeInteger(expectedAccountUpdatedAt),
            );
            const version = this.db
              .prepare(
                'SELECT updated_at FROM accounts WHERE id=? AND deleted=0 AND disabled=0 AND type<>?',
              )
              .pluck()
              .get(accountId, ACCOUNT_TYPE_CREDIT_CARD);
            const previous = this.db
              .prepare('SELECT COALESCE(MAX(revision),0) FROM investment_events')
              .pluck()
              .get() as number;
            if (
              input.expectedUserId !== this.actorId ||
              version !== expectedAccountUpdatedAt ||
              previous !== expectedRevision
            ) {
              throw new ConflictError('账号、结算账户或投资记录已变化，请刷新核对。');
            }
            const revision = previous + 1;
            requireInvestmentEvent({
              revision,
              accountId,
              name,
              date,
              kind,
              quantityMicros,
              amountCents,
              feeCents,
              priceCents,
            });
            this.db
              .prepare(
                `
        INSERT INTO investment_events(revision,account_id,name,date,kind,quantity_micros,amount_cents,fee_cents,price_cents)
        VALUES (?,?,?,?,?,?,?,?,?)
      `,
              )
              .run(
                revision,
                accountId,
                name,
                date,
                kind,
                quantityMicros,
                amountCents,
                feeCents,
                priceCents,
              );
            // Replay the entire candidate history under the write lock, including subsequent sales.
            investmentTotals(readInvestments(this.db).items);
            new AccountBalanceService(this.db).balances();
            return { statusCode: 201, response: { revision, request: input } };
          },
        ).response,
    );
  }
}
