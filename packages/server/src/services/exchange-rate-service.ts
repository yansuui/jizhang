import { randomUUID } from 'node:crypto';
import {
  CURRENCY_SCALE,
  convertToCny,
  exchangeDay,
  exchangeRateUnits,
  isCurrency,
  isExchangeDay,
  parseCurrencyAmount,
  type Currency,
  type ExchangeQuote,
  type QuoteVersion,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { requireFinancialOperationId, runFinancialOperation } from './financial-operation-store.js';
import { ConflictError, ValidationError } from './transaction-errors.js';

type DailyRate = QuoteVersion & { recordedAt: number };
type Fields = Record<string, unknown>;
type Pair = { from: Currency; day: string };

function check(value: unknown): asserts value {
  if (!value) throw new ValidationError('请核对币种、北京日期、金额和汇率。');
}
function object(body: unknown): Fields {
  check(body && typeof body === 'object' && !Array.isArray(body));
  return body as Fields;
}
function only(body: Fields, names: string[]) {
  check(Object.keys(body).every((key) => names.includes(key)));
}
function checked<T>(work: () => T) {
  try {
    return work();
  } catch (error) {
    if (error instanceof RangeError)
      throw new ValidationError('请核对金额精度和汇率，折算结果须在安全范围内。');
    throw error;
  }
}
function quote(pair: Pair, value: unknown, source: unknown): ExchangeQuote {
  check(
    typeof value === 'string' &&
      value.length <= 48 &&
      (source === 'manual' || source === 'statement'),
  );
  const result = { ...pair, to: 'CNY', value, source } as const;
  checked(() => exchangeRateUnits(result));
  return result;
}
function changed(): never {
  throw new ConflictError('账号或汇率版本已变化，请重新试算。');
}

// One immutable settings row per ledger, day, pair and revision. Fixed-width
// suffixes keep latest-version lookups on the settings primary key.
function prefix(pair: Pair) {
  return 'exchange.v1.' + pair.from + '.CNY.' + pair.day + '.';
}
function key(pair: Pair, revision: number) {
  return prefix(pair) + String(revision).padStart(16, '0');
}

export class ExchangeRateService {
  constructor(
    private readonly db: Db,
    private readonly userId: string,
    private readonly now = Date.now,
  ) {}

  options() {
    return {
      userId: this.userId,
      today: exchangeDay(this.now()),
      baseCurrency: 'CNY',
      currencies: CURRENCY_SCALE,
    };
  }

  private pair(input: Fields, now: number): Pair {
    const { expectedUserId, from, day } = input;
    check(
      typeof expectedUserId === 'string' &&
        expectedUserId &&
        isCurrency(from) &&
        isExchangeDay(day) &&
        day >= '2000-01-01' &&
        day <= exchangeDay(now),
    );
    if (expectedUserId !== this.userId) changed();
    return { from, day };
  }

  private read(pair: Pair, revision?: number): DailyRate | null {
    if (pair.from === 'CNY') return null;
    const row = (
      revision === undefined
        ? this.db
            .prepare(
              'SELECT key,value_json FROM settings WHERE key BETWEEN ? AND ? ORDER BY key DESC LIMIT 1',
            )
            .get(key(pair, 1), key(pair, Number.MAX_SAFE_INTEGER))
        : this.db
            .prepare('SELECT key,value_json FROM settings WHERE key=?')
            .get(key(pair, revision))
    ) as { key: string; value_json: string } | undefined;
    if (!row) return null;
    const rate = JSON.parse(row.value_json) as DailyRate;
    if (
      rate.from !== pair.from ||
      rate.day !== pair.day ||
      rate.billId !== null ||
      typeof rate.id !== 'string' ||
      !rate.id ||
      !Number.isSafeInteger(rate.revision) ||
      rate.revision < 1 ||
      key(pair, rate.revision) !== row.key ||
      !Number.isSafeInteger(rate.recordedAt)
    )
      throw new Error('Inconsistent exchange rate record');
    exchangeRateUnits(rate);
    return rate;
  }

  preview(body: unknown) {
    const input = object(body);
    only(input, ['expectedUserId', 'from', 'day', 'amount', 'ref', 'value']);
    const pair = this.pair(input, this.now());
    const { amount, ref, value } = input;
    check(
      typeof amount === 'string' &&
        amount.length <= 48 &&
        (ref === undefined || value === undefined),
    );
    const original = checked(() => parseCurrencyAmount(pair.from, amount));
    const trial = value === undefined ? null : quote(pair, value, 'manual');
    const at = Date.parse(pair.day + 'T00:00:00+08:00');
    return this.db.transaction(() => {
      const latest = this.read(pair);
      let selected = trial ? null : latest;
      if (ref !== undefined) {
        const requested = object(ref);
        only(requested, ['id', 'revision']);
        check(
          typeof requested.id === 'string' &&
            requested.id &&
            typeof requested.revision === 'number' &&
            Number.isSafeInteger(requested.revision) &&
            requested.revision > 0,
        );
        if (!latest || requested.id !== latest.id || requested.revision > latest.revision)
          changed();
        selected = this.read(pair, requested.revision);
        if (!selected || selected.id !== latest.id) changed();
      }
      const converted = checked(() => convertToCny(original, at, trial ?? selected ?? undefined));
      return {
        userId: this.userId,
        day: pair.day,
        original,
        converted,
        latest,
        selected,
        trialValue: trial?.value ?? null,
      };
    })();
  }

  save(body: unknown) {
    const input = object(body);
    const operationId = requireFinancialOperationId(input.operationId);
    const now = this.now();
    return runFinancialOperation(
      this.db,
      {
        operationId,
        actorId: this.userId,
        method: 'POST',
        resource: '/api/v1/exchange-rates',
        canonicalPayload: input,
        now,
      },
      () => {
        only(input, [
          'operationId',
          'expectedUserId',
          'from',
          'to',
          'day',
          'source',
          'value',
          'expectedRevision',
        ]);
        const pair = this.pair(input, now);
        check(
          input.to === 'CNY' &&
            typeof input.expectedRevision === 'number' &&
            Number.isSafeInteger(input.expectedRevision) &&
            input.expectedRevision >= 0,
        );
        const confirmed = quote(pair, input.value, input.source);
        const latest = this.read(pair);
        if (
          (latest?.revision ?? 0) !== input.expectedRevision ||
          input.expectedRevision === Number.MAX_SAFE_INTEGER
        )
          changed();
        if (
          latest &&
          confirmed.source === latest.source &&
          exchangeRateUnits(latest) === exchangeRateUnits(confirmed)
        )
          throw new ValidationError('该日已保存相同汇率。');
        const revision = input.expectedRevision + 1;
        const rate: DailyRate = {
          ...confirmed,
          id: latest?.id ?? randomUUID(),
          revision,
          recordedAt: now,
          billId: null,
        };
        this.db
          .prepare('INSERT INTO settings(key,value_json,updated_at) VALUES (?,?,?)')
          .run(key(pair, revision), JSON.stringify(rate), now);
        return { statusCode: 201, response: { revision, rate, request: input } };
      },
    ).response;
  }
}
