import {
  TYPE_EXPENSE,
  TYPE_INCOME,
  parseYuanToCents,
  suggestExpenseCategory,
} from '@jizhang/shared';
import type { Db } from '../db/index.js';
import { normaliseTags } from './tags.js';
import { AiConfigService } from './ai-config-service.js';
import { AiProviderService } from './ai-provider-service.js';
import { wechatBillRows, type WechatBillRow } from './wechat-bill-ocr.js';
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
          date: {
            type: ['string', 'null'],
            description: 'YYYY-MM-DD HH:mm:ss 或 YYYY-MM-DD HH:mm（截图无时分时填 YYYY-MM-DD）',
          },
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

function currentDateTimeLabelFor(epochMs: number, timeZone: string | null): string {
  if (timeZone !== null) {
    const parts = new Intl.DateTimeFormat('en-US', {
      timeZone,
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      hourCycle: 'h23',
    }).formatToParts(new Date(epochMs));
    const get = (t: string) => parts.find((p) => p.type === t)?.value;
    const y = get('year');
    const m = get('month');
    const d = get('day');
    const rawH = get('hour');
    const min = get('minute');
    if (y && m && d && rawH && min) {
      const h = rawH === '24' ? '00' : rawH;
      return `${y}-${m}-${d} ${h}:${min}`;
    }
  }
  const date = new Date(epochMs);
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(
    date.getDate(),
  ).padStart(2, '0')} ${String(date.getHours()).padStart(2, '0')}:${String(
    date.getMinutes(),
  ).padStart(2, '0')}`;
}

function tzOffsetMsAt(epochMs: number, timeZone: string): number {
  const parts = new Intl.DateTimeFormat('en-US', {
    timeZone,
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    second: '2-digit',
    hourCycle: 'h23',
  }).formatToParts(new Date(epochMs));
  const get = (t: string) => Number(parts.find((p) => p.type === t)?.value ?? '0');
  const rawHour = get('hour');
  const asUtc = Date.UTC(
    get('year'),
    get('month') - 1,
    get('day'),
    rawHour === 24 ? 0 : rawHour,
    get('minute'),
    get('second'),
  );
  return asUtc - epochMs;
}

function wallTimeToEpochMs(
  year: number,
  month: number,
  day: number,
  hour: number,
  minute: number,
  second: number,
  timeZone: string | null,
): number | null {
  if (
    month < 1 || month > 12 ||
    day < 1 || day > 31 ||
    hour < 0 || hour > 23 ||
    minute < 0 || minute > 59 ||
    second < 0 || second > 59
  ) {
    return null;
  }
  const utcCheck = new Date(Date.UTC(year, month - 1, day, hour, minute, second));
  if (
    utcCheck.getUTCFullYear() !== year ||
    utcCheck.getUTCMonth() !== month - 1 ||
    utcCheck.getUTCDate() !== day
  ) {
    return null;
  }
  if (timeZone === null) {
    return new Date(year, month - 1, day, hour, minute, second).getTime();
  }
  const utcGuess = utcCheck.getTime();
  const offset1 = tzOffsetMsAt(utcGuess, timeZone);
  const candidate = utcGuess - offset1;
  const offset2 = tzOffsetMsAt(candidate, timeZone);
  return utcGuess - offset2;
}

function dayBoundsInZone(
  dayLabel: string,
  timeZone: string | null,
): { start: number; end: number } | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(dayLabel);
  if (match === null) return null;
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const start = wallTimeToEpochMs(year, month, day, 0, 0, 0, timeZone);
  const nextUtc = new Date(Date.UTC(year, month - 1, day + 1));
  const end = wallTimeToEpochMs(
    nextUtc.getUTCFullYear(),
    nextUtc.getUTCMonth() + 1,
    nextUtc.getUTCDate(),
    0,
    0,
    0,
    timeZone,
  );
  if (start === null || end === null) return null;
  return { start, end };
}

function isMidnightInZone(epochMs: number, timeZone: string | null): boolean {
  const label = todayLabelFor(epochMs, timeZone);
  const bounds = dayBoundsInZone(label, timeZone);
  return bounds !== null && bounds.start === epochMs;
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

function parseDate(value: unknown, nowMs: number, timeZone: string | null): number | null {
  if (typeof value === 'number' && Number.isFinite(value)) {
    const normalized = Math.round(value);
    return Number.isSafeInteger(normalized) &&
      normalized >= MIN_DATE_MS &&
      normalized <= nowMs + FUTURE_SLACK_MS
      ? normalized
      : null;
  }
  if (typeof value !== 'string') return null;
  const match =
    /^(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2})(?:\.(\d{1,3}))?)?(Z|[+-]\d{2}:?\d{2})?)?$/.exec(
      value.trim(),
    );
  if (match === null) return null;

  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = match[4] !== undefined ? Number(match[4]) : 0;
  const minute = match[5] !== undefined ? Number(match[5]) : 0;
  const second = match[6] !== undefined ? Number(match[6]) : 0;
  const millis = match[7] !== undefined ? Number(match[7].padEnd(3, '0')) : 0;
  const tzToken = match[8];

  let result: number | null;
  if (tzToken !== undefined) {
    if (
      month < 1 || month > 12 ||
      day < 1 || day > 31 ||
      hour < 0 || hour > 23 ||
      minute < 0 || minute > 59 ||
      second < 0 || second > 59
    ) {
      return null;
    }
    const utcCheck = new Date(Date.UTC(year, month - 1, day, hour, minute, second, millis));
    if (
      utcCheck.getUTCFullYear() !== year ||
      utcCheck.getUTCMonth() !== month - 1 ||
      utcCheck.getUTCDate() !== day
    ) {
      return null;
    }
    if (tzToken === 'Z') {
      result = utcCheck.getTime();
    } else {
      const tzMatch = /^([+-])(\d{2}):?(\d{2})$/.exec(tzToken);
      if (tzMatch === null) return null;
      const sign = tzMatch[1] === '+' ? 1 : -1;
      const offHours = Number(tzMatch[2]);
      const offMins = Number(tzMatch[3]);
      if (offHours > 23 || offMins > 59) return null;
      const offsetMs = sign * (offHours * 60 + offMins) * 60_000;
      result = utcCheck.getTime() - offsetMs;
    }
  } else {
    const base = wallTimeToEpochMs(year, month, day, hour, minute, second, timeZone);
    result = base === null ? null : base + millis;
  }

  if (
    result === null ||
    !Number.isSafeInteger(result) ||
    result < MIN_DATE_MS ||
    result > nowMs + FUTURE_SLACK_MS
  ) {
    return null;
  }
  return result;
}

// Vision separates columns with " | " and can put the label, date and clock on
// consecutive lines. Ignore status bar clocks, order creation and ambiguous labels.
function paymentTimestamp(text: string, nowMs: number, timeZone: string | null): number | null {
  const parts = text.normalize('NFKC')
    .replace(/\r\n?/g, '\n')
    .replace(/[ \t|]+/g, ' ')
    .split(/^ *(?:付款|支付|交易) *(?:成功)? *时间/m);
  if (parts.length !== 2 || !parts[1]) return null;

  const value = parts[1]
    .replace(/^ *:? *\n? */, '')
    .replace(/^(\d{4}) *年 *(\d{1,2}) *月 *(\d{1,2}) *日/, '$1-$2-$3 ')
    .replace(/ *[./-] */g, '-')
    .replace(/ *: */g, ':');
  const match = /^(\d{4}-\d{1,2}-\d{1,2})(?: +|T| *\n *)(\d{1,2}:\d{2}(?::\d{2})?) *(?:\n|$)/.exec(value);
  return match ? parseDate(`${match[1]} ${match[2]}`, nowMs, timeZone) : null;
}

function matchCategory(
  record: Record<string, unknown>,
  type: 0 | 1 | null,
  categories: readonly CategoryChoice[],
  note: string,
  missing: boolean,
): { categoryId: string | null; categorySuggested?: boolean } {
  const unresolved = { categoryId: null };
  if (type === null) return unresolved;
  const allowed = categories.filter((category) => category.type === type);
  const id = typeof record['categoryId'] === 'string' ? record['categoryId'].trim() : '';
  if (id && !missing && allowed.some((category) => category.id === id)) return { categoryId: id };

  // Some providers return the category label instead of its ID. Never accept a stale ID,
  // a parent, or a same-name collision as an authoritative choice.
  const name = typeof record['categoryName'] === 'string' ? record['categoryName'].trim() : '';
  const label = missing ? '' : id || name;
  const byName = (value: string) => allowed.filter((category) => category.name === value);
  let matches = label ? byName(label) : [];
  if (!label && note) {
    matches = allowed.filter((category) => category.name.length >= 2 && note.includes(category.name));
    if (matches.length === 0 && type === TYPE_EXPENSE) {
      const suggestion = suggestExpenseCategory(note);
      if (suggestion) matches = byName(suggestion);
    }
  }
  return matches.length === 1 ? { categoryId: matches[0]!.id, categorySuggested: true } : unresolved;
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

// Reconcile by transaction, never by array position. Model results can omit a
// line, reorder the list, or add an aggregate. An amount alone cannot identify
// the merchant, and two identical charges on one screen are still two rows.
function reconcileWechatRows(
  rows: WechatBillRow[],
  records: Record<string, unknown>[],
  accounts: readonly AccountChoice[],
): Record<string, unknown>[] {
  const remaining = [...records];
  return rows.map((row) => {
    const index = remaining.findIndex((r) =>
      parseAmount(r) === row.amountCents && parseType(r['type']) === row.type &&
      typeof r['note'] === 'string' && notesSimilar(r['note'], row.note));
    const matched = index < 0 ? undefined : remaining.splice(index, 1)[0];
    const account = accounts.find((a) => a.id === matched?.['accountId']);
    const verified = account && account.name.length >= 2 &&
      !['微信', '微信支付', '支付宝', '支付宝支付'].includes(account.name) && row.method?.includes(account.name);
    return {
      ...matched,
      type: row.type, amountCents: row.amountCents, date: row.date, note: row.note,
      accountId: verified ? account.id : null,
      isRefundCandidate: row.isRefundCandidate || matched?.['isRefundCandidate'] === true,
      missing: Array.isArray(matched?.['missing'])
        ? matched['missing'].filter((key) => key === 'category' || key === 'account') : [],
    };
  });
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
    const names = new Map(categoryRows.map((row) => [row.id, row.name]));
    const categories = categoryRows
      .filter((row) => !parentIds.has(row.id))
      .map(({ id, name, type, parent_id }) => ({
        id, name, type, ...(parent_id === null ? {} : { parentName: names.get(parent_id) }),
      }));
    const accounts = this.db
      .prepare('SELECT id, name, type FROM accounts WHERE deleted = 0 AND disabled = 0 ORDER BY sort_order, name')
      .all() as AccountChoice[];
    return { categories, accounts };
  }

  private normalizeImageItems(
    raw: unknown,
    image: ParsedImageInput,
    categories: readonly CategoryChoice[],
    accounts: readonly AccountChoice[],
    nowMs: number,
    timeZone: string | null,
  ): Omit<AiBillOcrCandidate, 'duplicateInBatch' | 'ledgerDuplicates' | 'defaultSelected'>[] {
    const envelope = asRecord(raw);
    const items = envelope['items'];
    if (!Array.isArray(items)) throw new AiResponseInvalidError();
    const records = items.map(asRecord);
    const evidence = wechatBillRows(image.ocrText, image.sourceHint, todayLabelFor(nowMs, timeZone));
    // Without a header a cropped row can also be part of another app's export.
    // Only repair a short result in that case, preserving complete model responses.
    const useRows = evidence && records.length <= MAX_EXTRACTED_ITEMS &&
      (!evidence.cropped || records.length < evidence.rows.length);
    const list = useRows ? reconcileWechatRows(evidence.rows, records, accounts) : records;
    const imageIndex = image.index;
    const paidAt = !useRows && list.length === 1 ? paymentTimestamp(image.ocrText, nowMs, timeZone) : null;

    const normalized: Omit<AiBillOcrCandidate, 'duplicateInBatch' | 'ledgerDuplicates' | 'defaultSelected'>[] = [];
    for (let i = 0; i < list.length; i += 1) {
      const record = list[i]!;
      const declaredMissing = new Set(
        Array.isArray(record['missing'])
          ? (record['missing'] as unknown[]).filter((v): v is string => typeof v === 'string')
          : [],
      );
      const isRefundCandidate = record['isRefundCandidate'] === true;
      const parsedType = declaredMissing.has('type') ? null : parseType(record['type']);
      const type = isRefundCandidate && parsedType === null ? TYPE_INCOME : parsedType;
      const amountCents = declaredMissing.has('amount') ? null : parseAmount(record);
      const modelDate = declaredMissing.has('date') ? null : parseDate(record['date'], nowMs, timeZone);
      const date = type === TYPE_EXPENSE && !isRefundCandidate ? paidAt ?? modelDate : modelDate;

      const rawAccId = declaredMissing.has('account') ? null : record['accountId'];
      const accountId =
        typeof rawAccId === 'string' && accounts.some((a) => a.id === rawAccId)
          ? rawAccId
          : null;

      const note = typeof record['note'] === 'string' ? record['note'].trim().slice(0, 200) : '';
      const category = matchCategory(record, type, categories, note, declaredMissing.has('category'));
      const tags = Array.isArray(record['tags']) ? normaliseTags(record['tags']) : [];

      const missing: AiBillOcrCandidate['missing'] = [];
      if (amountCents === null) missing.push('amount');
      if (type === null) missing.push('type');
      if (category.categoryId === null) missing.push('category');
      if (accountId === null) missing.push('account');
      if (date === null) missing.push('date');

      normalized.push({
        candidateId: `img${imageIndex}-${i}`,
        imageIndex,
        type,
        amountCents,
        date,
        ...category,
        accountId,
        note,
        tags,
        isRefundCandidate,
        missing,
      });
    }
    return normalized;
  }

  private lookupLedgerDuplicates(
    dates: readonly number[],
    timeZone: string | null,
  ): Map<string, LedgerRowForDedup[]> {
    const uniqueDayLabels = [...new Set(dates.map((d) => todayLabelFor(d, timeZone)))];
    const map = new Map<string, LedgerRowForDedup[]>();
    if (uniqueDayLabels.length === 0) return map;

    const clauses: string[] = [];
    const params: number[] = [];
    for (const label of uniqueDayLabels) {
      const bounds = dayBoundsInZone(label, timeZone);
      if (bounds === null) continue;
      clauses.push('(t.date >= ? AND t.date < ?)');
      params.push(bounds.start, bounds.end);
    }
    if (clauses.length === 0) return map;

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
      const key = `${todayLabelFor(row.date, timeZone)}:${row.type}:${row.amount_cents}`;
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
    const currentDateTime = currentDateTimeLabelFor(nowMs, timeZone);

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
        facts: { sourceHint: image.sourceHint, imageIndex: image.index, currentDateTime },
      };

      try {
        const raw = await this.provider.complete(stored, secret, context, {
          timeoutMs: Math.min(stored.timeoutMs, remainingMs),
        });
        const items = this.normalizeImageItems(raw, image, categories, accounts, nowMs, timeZone);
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
      timeZone,
    );

    const finalItems: AiBillOcrCandidate[] = [];
    for (const candidate of baseCandidates) {
      let duplicateInBatch: AiBillOcrCandidate['duplicateInBatch'] = null;
      if (candidate.date !== null && candidate.amountCents !== null && candidate.type !== null) {
        const candidateDate = candidate.date;
        const candidateDay = todayLabelFor(candidateDate, timeZone);
        const candidateMidnight = isMidnightInZone(candidateDate, timeZone);
        const prior = finalItems.find(
          (prev) =>
            prev.imageIndex !== candidate.imageIndex &&
            prev.date !== null &&
            todayLabelFor(prev.date, timeZone) === candidateDay &&
            prev.amountCents === candidate.amountCents &&
            prev.type === candidate.type &&
            notesSimilar(prev.note, candidate.note) &&
            (Math.abs(prev.date - candidateDate) <= 120_000 ||
              candidateMidnight ||
              isMidnightInZone(prev.date, timeZone)),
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
        const key = `${todayLabelFor(candidate.date, timeZone)}:${candidate.type}:${candidate.amountCents}`;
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
        !candidate.categorySuggested &&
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
