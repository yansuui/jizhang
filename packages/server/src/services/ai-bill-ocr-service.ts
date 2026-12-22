import {
  TYPE_EXPENSE,
  TYPE_INCOME,
  dateOnly,
  dayStart,
  parseYuanToCents,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { normaliseTags } from './tags.js';
import { AiConfigService } from './ai-config-service.js';
import { AiProviderService } from './ai-provider-service.js';
import {
  AiError,
  AiInputError,
  AiProviderTimeoutError,
  AiResponseInvalidError,
  type AiBillOcrCandidate,
  type AiBillOcrImageResult,
  type AiBillOcrLedgerDuplicate,
  type AiBillOcrParseResult,
  type AiBillOcrSourceHint,
  type AiPromptContext,
} from './ai-types.js';

const MAX_IMAGES = 10;
const MAX_TEXT_PER_IMAGE = 16_000;
const MAX_TOTAL_TEXT = 100_000;
const MAX_EXTRACTED_ITEMS = 100;
const MAX_TOTAL_DEADLINE_MS = 180_000;
const FUTURE_SLACK_MS = 86_400_000;
const MIN_DATE_MS = Date.UTC(2000, 0, 1);
const ALLOWED_SOURCES = new Set<AiBillOcrSourceHint>(['wechat', 'alipay', 'bank', 'auto']);

const BILL_OCR_RESPONSE_SCHEMA: Record<string, unknown> = {
  type: 'object',
  properties: {
    items: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          type: { type: ['string', 'null'], enum: ['expense', 'income', null] },
          amountYuan: { type: ['number', 'string', 'null'] },
          date: { type: ['string', 'null'], description: 'YYYY-MM-DD' },
          note: { type: ['string', 'null'] },
          categoryId: { type: ['string', 'null'] },
          accountId: { type: ['string', 'null'] },
          tags: { type: 'array', items: { type: 'string' } },
          isRefundCandidate: { type: 'boolean' },
          missing: { type: 'array', items: { type: 'string' } },
        },
        required: [
          'type',
          'amountYuan',
          'date',
          'note',
          'categoryId',
          'accountId',
          'tags',
          'isRefundCandidate',
          'missing',
        ],
      },
    },
  },
  required: ['items'],
};

interface ParsedImageInput {
  readonly index: number;
  readonly ocrText: string;
  readonly sourceHint: AiBillOcrSourceHint;
}

interface CategoryChoice {
  readonly id: string;
  readonly name: string;
  readonly type: number;
}

interface AccountChoice {
  readonly id: string;
  readonly name: string;
  readonly type: number;
}

interface CategoryRow extends CategoryChoice {
  readonly parent_id: string | null;
}

interface LedgerRowForDedup {
  readonly id: string;
  readonly type: number;
  readonly amount_cents: number;
  readonly date: number;
  readonly account_id: string;
  readonly account_name: string | null;
  readonly category_name: string | null;
  readonly note: string;
}

function validateTimeZone(value: unknown): string | null {
  if (value === undefined || value === null || value === '') return null;
  if (typeof value !== 'string' || value.length > 64) {
    throw new AiInputError('时区参数无效。');
  }
  const tz = value.trim();
  try {
    new Intl.DateTimeFormat('en-CA', { timeZone: tz }).format(new Date(0));
    return tz;
  } catch {
    throw new AiInputError('时区参数无效。');
  }
}

function todayLabelFor(epochMs: number, timeZone: string | null): string {
  if (timeZone !== null) {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).formatToParts(new Date(epochMs));
    const y = parts.find((p) => p.type === 'year')?.value;
    const m = parts.find((p) => p.type === 'month')?.value;
    const d = parts.find((p) => p.type === 'day')?.value;
    if (y && m && d) return `${y}-${m}-${d}`;
  }
  const date = new Date(epochMs);
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(
    date.getDate(),
  ).padStart(2, '0')}`;
}

function parseInput(raw: unknown): { images: ParsedImageInput[]; timeZone: string | null } {
  if (typeof raw !== 'object' || raw === null || Array.isArray(raw)) {
    throw new AiInputError('请求体格式无效。');
  }
  const record = raw as Record<string, unknown>;
  const timeZone = validateTimeZone(record['timeZone']);
  const imagesRaw = record['images'];
  if (!Array.isArray(imagesRaw) || imagesRaw.length === 0 || imagesRaw.length > MAX_IMAGES) {
    throw new AiInputError(`单次请上传 1 到 ${MAX_IMAGES} 张账单图片。`);
  }

  const seenIndices = new Set<number>();
  let totalChars = 0;
  const images: ParsedImageInput[] = [];

  for (const entry of imagesRaw) {
    if (typeof entry !== 'object' || entry === null || Array.isArray(entry)) {
      throw new AiInputError('图片识别输入项格式无效。');
    }
    const item = entry as Record<string, unknown>;
    const index = item['index'];
    if (typeof index !== 'number' || !Number.isInteger(index) || index < 0 || index >= MAX_IMAGES) {
      throw new AiInputError('图片序号无效。');
    }
    if (seenIndices.has(index)) {
      throw new AiInputError('图片序号不能重复。');
    }
    seenIndices.add(index);

    const ocrTextRaw = item['ocrText'];
    if (typeof ocrTextRaw !== 'string') {
      throw new AiInputError('OCR 文本不能为空。');
    }
    const ocrText = ocrTextRaw.trim();
    if (ocrText.length === 0) {
      throw new AiInputError('OCR 文本不能为空。');
    }
    if (ocrText.length > MAX_TEXT_PER_IMAGE) {
      throw new AiInputError(`单张图片文字不能超过 ${MAX_TEXT_PER_IMAGE} 个字符。`);
    }
    totalChars += ocrText.length;
    if (totalChars > MAX_TOTAL_TEXT) {
      throw new AiInputError(`本批图片总文字量超过 ${MAX_TOTAL_TEXT} 字符上限，请分批上传。`);
    }

    const sourceRaw = item['sourceHint'] ?? 'auto';
    if (typeof sourceRaw !== 'string' || !ALLOWED_SOURCES.has(sourceRaw as AiBillOcrSourceHint)) {
      throw new AiInputError('截图来源提示无效。');
    }
    images.push({ index, ocrText, sourceHint: sourceRaw as AiBillOcrSourceHint });
  }

  images.sort((a, b) => a.index - b.index);
  return { images, timeZone };
}

function asRecord(value: unknown): Record<string, unknown> {
  if (typeof value === 'object' && value !== null && !Array.isArray(value)) {
    return value as Record<string, unknown>;
  }
  if (typeof value === 'string') {
    try {
      const parsed: unknown = JSON.parse(value);
      if (typeof parsed === 'object' && parsed !== null && !Array.isArray(parsed)) {
        return parsed as Record<string, unknown>;
      }
    } catch {
      // Throw stable error below.
    }
  }
  throw new AiResponseInvalidError();
}

function parseType(value: unknown): 0 | 1 | null {
  if (value === TYPE_EXPENSE || value === 'expense' || value === '支出') return TYPE_EXPENSE;
  if (value === TYPE_INCOME || value === 'income' || value === '收入') return TYPE_INCOME;
  return null;
}

function parseAmount(record: Record<string, unknown>): number | null {
  const cents = record['amountCents'];
  if (typeof cents === 'number' && Number.isSafeInteger(cents) && cents > 0) return cents;
  const yuan = record['amountYuan'] ?? record['amount'];
  if (typeof yuan !== 'string' && typeof yuan !== 'number') return null;
  const parsed = parseYuanToCents(String(yuan));
  return parsed !== null && Number.isSafeInteger(parsed) && parsed > 0 ? parsed : null;
}

function parseDate(value: unknown, nowMs: number): number | null {
  if (typeof value === 'number' && Number.isFinite(value)) {
    const normalized = dateOnly(value);
    return normalized >= MIN_DATE_MS && normalized <= nowMs + FUTURE_SLACK_MS ? normalized : null;
  }
  if (typeof value !== 'string') return null;
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value.trim());
  if (match === null) return null;
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const result = dayStart(year, month - 1, day);
  const check = new Date(result);
  if (
    check.getFullYear() !== year ||
    check.getMonth() !== month - 1 ||
    check.getDate() !== day ||
    result < MIN_DATE_MS ||
    result > nowMs + FUTURE_SLACK_MS
  ) {
    return null;
  }
  return result;
}

function normalizeNoteKey(note: string): string {
  return note
    .toLowerCase()
    .replace(/[\s\p{P}\p{S}]+/gu, '');
}

function notesSimilar(a: string, b: string): boolean {
  const na = normalizeNoteKey(a);
  const nb = normalizeNoteKey(b);
  if (na.length === 0 || nb.length === 0) return false;
  if (na === nb) return true;
  const shorter = na.length <= nb.length ? na : nb;
  const longer = na.length <= nb.length ? nb : na;
  return shorter.length >= 2 && longer.includes(shorter);
}

export class AiBillOcrService {
  constructor(
    private readonly db: Db,
    private readonly config: AiConfigService,
    private readonly provider: AiProviderService,
    private readonly now: () => number = () => Date.now(),
  ) {}

  private choices(): { categories: CategoryChoice[]; accounts: AccountChoice[] } {
    const categoryRows = this.db
      .prepare(
        `SELECT id, name, type, parent_id
           FROM categories
          WHERE deleted = 0
          ORDER BY type, sort_order, name`,
      )
      .all() as CategoryRow[];
    const parentIds = new Set(
      categoryRows.filter((row) => row.parent_id !== null).map((row) => row.parent_id as string),
    );
    const categories = categoryRows
      .filter((row) => row.type === TYPE_INCOME || !parentIds.has(row.id))
      .map(({ id, name, type }) => ({ id, name, type }));
    const accounts = this.db
      .prepare('SELECT id, name, type FROM accounts WHERE deleted = 0 ORDER BY sort_order, name')
      .all() as AccountChoice[];
    return { categories, accounts };
  }

  private normalizeImageItems(
    raw: unknown,
    imageIndex: number,
    categories: readonly CategoryChoice[],
    accounts: readonly AccountChoice[],
    nowMs: number,
  ): Omit<AiBillOcrCandidate, 'duplicateInBatch' | 'ledgerDuplicates' | 'defaultSelected'>[] {
    const envelope = asRecord(raw);
    const list = envelope['items'];
    if (!Array.isArray(list)) throw new AiResponseInvalidError();

    const normalized: Omit<AiBillOcrCandidate, 'duplicateInBatch' | 'ledgerDuplicates' | 'defaultSelected'>[] = [];
    for (let i = 0; i < list.length; i += 1) {
      const record = asRecord(list[i]);
      const declaredMissing = new Set(
        Array.isArray(record['missing'])
          ? (record['missing'] as unknown[]).filter((v): v is string => typeof v === 'string')
          : [],
      );
      const isRefundCandidate = record['isRefundCandidate'] === true;
      const parsedType = declaredMissing.has('type') ? null : parseType(record['type']);
      const type = isRefundCandidate && parsedType === null ? TYPE_INCOME : parsedType;
      const amountCents = declaredMissing.has('amount') ? null : parseAmount(record);
      const date = declaredMissing.has('date') ? null : parseDate(record['date'], nowMs);

      const allowedCategories = type === null ? [] : categories.filter((c) => c.type === type);
      const rawCatId = declaredMissing.has('category') ? null : record['categoryId'];
      const categoryId =
        typeof rawCatId === 'string' && allowedCategories.some((c) => c.id === rawCatId)
          ? rawCatId
          : null;

      const rawAccId = declaredMissing.has('account') ? null : record['accountId'];
      const accountId =
        typeof rawAccId === 'string' && accounts.some((a) => a.id === rawAccId)
          ? rawAccId
          : null;

      const note = typeof record['note'] === 'string' ? record['note'].trim().slice(0, 200) : '';
      const tags = Array.isArray(record['tags']) ? normaliseTags(record['tags']) : [];

      const missing: AiBillOcrCandidate['missing'] = [];
      if (amountCents === null) missing.push('amount');
      if (type === null) missing.push('type');
      if (categoryId === null) missing.push('category');
      if (accountId === null) missing.push('account');
      if (date === null) missing.push('date');

      normalized.push({
        candidateId: `img${imageIndex}-${i}`,
        imageIndex,
        type,
        amountCents,
        date,
        categoryId,
        accountId,
        note,
        tags,
        isRefundCandidate,
        missing,
      });
    }
    return normalized;
  }

  private lookupLedgerDuplicates(dates: readonly number[]): Map<string, LedgerRowForDedup[]> {
    const uniqueDays = [...new Set(dates.map((d) => dateOnly(d)))];
    const map = new Map<string, LedgerRowForDedup[]>();
    if (uniqueDays.length === 0) return map;

    const clauses: string[] = [];
    const params: number[] = [];
    for (const startMs of uniqueDays) {
      const next = new Date(startMs);
      next.setDate(next.getDate() + 1);
      clauses.push('(t.date >= ? AND t.date < ?)');
      params.push(startMs, next.getTime());
    }

    const rows = this.db
      .prepare(
        `SELECT t.id, t.type, t.amount_cents, t.date, t.account_id, t.note,
                a.name AS account_name, c.name AS category_name
           FROM transactions t
           LEFT JOIN accounts a ON a.id = t.account_id
           LEFT JOIN categories c ON c.id = t.category_id
          WHERE t.deleted = 0 AND (${clauses.join(' OR ')})
          ORDER BY t.updated_at DESC, t.id DESC`,
      )
      .all(...params) as LedgerRowForDedup[];

    for (const row of rows) {
      const key = `${dateOnly(row.date)}:${row.type}:${row.amount_cents}`;
      const bucket = map.get(key) ?? [];
      bucket.push(row);
      map.set(key, bucket);
    }
    return map;
  }

  async parse(rawInput: unknown): Promise<AiBillOcrParseResult> {
    const { images, timeZone } = parseInput(rawInput);
    const stored = this.config.getStoredOrThrow();
    const secret = this.config.getSecretOrThrow(stored);
    const { categories, accounts } = this.choices();
    const nowMs = this.now();
    const today = todayLabelFor(nowMs, timeZone);

    const totalBudgetMs = Math.min(MAX_TOTAL_DEADLINE_MS, stored.timeoutMs * images.length);
    const deadline = this.now() + totalBudgetMs;

    const baseCandidates: Omit<
      AiBillOcrCandidate,
      'duplicateInBatch' | 'ledgerDuplicates' | 'defaultSelected'
    >[] = [];
    const imageResults: AiBillOcrImageResult[] = [];
    let firstError: unknown = null;

    for (const image of images) {
      const remainingMs = deadline - this.now();
      if (remainingMs <= 0) {
        const timeoutErr = new AiProviderTimeoutError();
        if (firstError === null) firstError = timeoutErr;
        imageResults.push({
          imageIndex: image.index,
          status: 'failed',
          extractedCount: 0,
          errorCode: timeoutErr.code,
          errorMessage: timeoutErr.message,
        });
        continue;
      }

      const context: AiPromptContext = {
        feature: 'bill-ocr',
        input: image.ocrText,
        categories,
        accounts,
        model: stored.model,
        today,
        responseSchema: BILL_OCR_RESPONSE_SCHEMA,
        facts: { sourceHint: image.sourceHint, imageIndex: image.index },
      };

      try {
        const raw = await this.provider.complete(stored, secret, context, {
          timeoutMs: Math.min(stored.timeoutMs, remainingMs),
        });
        const items = this.normalizeImageItems(raw, image.index, categories, accounts, nowMs);
        baseCandidates.push(...items);
        imageResults.push({
          imageIndex: image.index,
          status: 'ok',
          extractedCount: items.length,
          errorCode: null,
          errorMessage: null,
        });
      } catch (error) {
        if (firstError === null) firstError = error;
        const code = error instanceof AiError ? error.code : 'AI_PROVIDER_ERROR';
        const message = error instanceof AiError ? error.message : '这张图片暂时无法解析，请稍后重试。';
        imageResults.push({
          imageIndex: image.index,
          status: 'failed',
          extractedCount: 0,
          errorCode: code,
          errorMessage: message,
        });
      }
    }

    const succeededCount = imageResults.filter((r) => r.status === 'ok').length;
    if (succeededCount === 0 && firstError !== null) {
      throw firstError;
    }

    if (baseCandidates.length > MAX_EXTRACTED_ITEMS) {
      throw new AiInputError(
        `本次识别到 ${baseCandidates.length} 条记录，超过单次 ${MAX_EXTRACTED_ITEMS} 条上限，请分批上传截图。`,
      );
    }

    const ledgerIndex = this.lookupLedgerDuplicates(
      baseCandidates.map((c) => c.date).filter((d): d is number => d !== null),
    );

    const finalItems: AiBillOcrCandidate[] = [];
    for (const candidate of baseCandidates) {
      let duplicateInBatch: AiBillOcrCandidate['duplicateInBatch'] = null;
      if (candidate.date !== null && candidate.amountCents !== null && candidate.type !== null) {
        const prior = finalItems.find(
          (prev) =>
            prev.imageIndex !== candidate.imageIndex &&
            prev.date === candidate.date &&
            prev.amountCents === candidate.amountCents &&
            prev.type === candidate.type &&
            notesSimilar(prev.note, candidate.note),
        );
        if (prior !== undefined) {
          duplicateInBatch = {
            matchedCandidateId: prior.candidateId,
            matchedImageIndex: prior.imageIndex,
          };
        }
      }

      let ledgerDuplicates: AiBillOcrLedgerDuplicate[] = [];
      if (candidate.date !== null && candidate.amountCents !== null && candidate.type !== null) {
        const key = `${candidate.date}:${candidate.type}:${candidate.amountCents}`;
        const matches = ledgerIndex.get(key) ?? [];
        const sorted = [...matches].sort((a, b) => {
          const aSame = candidate.accountId !== null && a.account_id === candidate.accountId ? 1 : 0;
          const bSame = candidate.accountId !== null && b.account_id === candidate.accountId ? 1 : 0;
          return bSame - aSame;
        });
        ledgerDuplicates = sorted.slice(0, 3).map((row) => ({
          id: row.id,
          date: row.date,
          amountCents: row.amount_cents,
          accountName: row.account_name ?? '未命名账户',
          categoryName: row.category_name ?? '未分类',
          note: row.note,
        }));
      }

      const defaultSelected =
        candidate.type === TYPE_EXPENSE &&
        !candidate.isRefundCandidate &&
        candidate.missing.length === 0 &&
        duplicateInBatch === null &&
        ledgerDuplicates.length === 0;

      finalItems.push({
        ...candidate,
        duplicateInBatch,
        ledgerDuplicates,
        defaultSelected,
      });
    }

    return {
      items: finalItems,
      imageResults,
      totalExtracted: finalItems.length,
    };
  }
}
