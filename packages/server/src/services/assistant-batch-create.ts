import { createHash } from 'node:crypto';
import type { AssistantPreparedTool, AssistantToolContext, InternalTool } from './assistant-tool-registry.js';
import { AssistantActionStaleError, assistantJsonObject, AssistantValidationError, type AssistantJsonObject } from './assistant-types.js';
import { dayScope } from './assistant-workspace-store.js';
import { MAX_BATCH_CREATE_ITEMS, parseFundPurpose } from './transaction-service.js';
import { MAX_TAG_LENGTH, MAX_TAGS, normaliseTags } from './tags.js';

const toolName = 'transaction.batch-create';
const fields = {
  type: { enum: ['expense', 'income', 0, 1, null] },
  amountCents: { type: ['integer', 'null'], minimum: 1 },
  categoryId: { type: ['string', 'null'] },
  accountId: { type: ['string', 'null'] },
  date: { type: ['string', 'integer', 'null'] },
  note: { type: 'string', maxLength: 200 },
  tags: { type: 'array', maxItems: MAX_TAGS, items: { type: 'string', maxLength: MAX_TAG_LENGTH } },
  fundPurpose: { enum: ['growth', 'reserve', 'essentials', 'joy', null] },
};

function parseBatch(value: unknown): AssistantJsonObject {
  const args = assistantJsonObject(value, '批量记账参数');
  const items = args['items'];
  if (Object.keys(args).length !== 1 || !Array.isArray(items) || !items.length || items.length > MAX_BATCH_CREATE_ITEMS) {
    throw new AssistantValidationError(`仅接受 1 至 ${MAX_BATCH_CREATE_ITEMS} 笔普通收支。`);
  }
  for (const item of items) {
    const row = assistantJsonObject(item, '单笔账单');
    if (!Object.keys(row).length || Object.keys(row).some((key) => !Object.hasOwn(fields, key))) {
      throw new AssistantValidationError('请逐笔提供普通收支字段。退款、工资和转账需单独处理。');
    }
  }
  // Keep omitted fields distinct from explicit null until preference matching has run.
  return args;
}

function optionalId(value: unknown): string | null {
  if (value == null) return null;
  if (typeof value !== 'string' || !value.trim() || value.length > 200) throw new AssistantValidationError('请核对账户和分类。');
  return value.trim();
}

const dayMs = 86_400_000;
function ledgerDate(value: unknown, now: number): number | null {
  if (value == null) return null;
  const date = typeof value === 'string' ? dayScope(value, 'Asia/Shanghai').from
    : typeof value === 'number' && Number.isSafeInteger(value)
      ? Math.floor((value + 8 * 3600000) / dayMs) * dayMs - 8 * 3600000 : NaN;
  if (!Number.isSafeInteger(date) || date < Date.UTC(2000, 0, 1) || date > now + dayMs) {
    throw new AssistantValidationError('请核对账单日期。');
  }
  return date;
}

function normalizeItem(row: AssistantJsonObject, now: number) {
  let type = row['type'] ?? null;
  if (type === 'expense') type = 0;
  if (type === 'income') type = 1;
  if (type !== 0 && type !== 1 && type !== null) throw new AssistantValidationError('请核对收支类型。');
  const amountCents = row['amountCents'] ?? null;
  if (amountCents !== null && (typeof amountCents !== 'number' || !Number.isSafeInteger(amountCents) || amountCents <= 0)) {
    throw new AssistantValidationError('每笔金额需为正整数分。');
  }
  const note = row['note'] === undefined ? '' : row['note'];
  const tags = row['tags'] === undefined ? [] : row['tags'];
  if (typeof note !== 'string' || note.length > 200 || !Array.isArray(tags) || tags.length > MAX_TAGS ||
    tags.some((tag) => typeof tag !== 'string' || !tag.trim() || tag.length > MAX_TAG_LENGTH)) {
    throw new AssistantValidationError('请核对每笔账单的备注和标签。');
  }
  return {
    type, amountCents, categoryId: optionalId(row['categoryId']), accountId: optionalId(row['accountId']),
    date: ledgerDate(row['date'], now), note: note.trim(), tags: normaliseTags(tags), fundPurpose: parseFundPurpose(row['fundPurpose'] ?? null),
  };
}

/** Detect same-day candidates both inside this request and in the live ledger, including timed OCR rows. */
function previewBatch(c: AssistantToolContext, args: AssistantJsonObject): AssistantPreparedTool {
  const now = c.now();
  const items = (args['items'] as readonly AssistantJsonObject[]).map((row) => normalizeItem(row, now));
  const sameDay = c.db.prepare(`SELECT COUNT(*) AS n FROM transactions WHERE deleted=0 AND date>=? AND date<?
    AND type=? AND account_id=? AND amount_cents=?`);
  const counts = new Map<string, { batch: number; ledger: number }>();
  const matches = items.map(({ type, amountCents, accountId, date }) => {
    if (type === null || amountCents === null || accountId === null || date === null) return null;
    const key = JSON.stringify([type, amountCents, accountId, date]);
    let group = counts.get(key);
    if (!group) {
      const { n } = sameDay.get(date, date + dayMs, type, accountId, amountCents) as { n: number };
      group = { batch: 0, ledger: n };
      counts.set(key, group);
    }
    group.batch++;
    return group;
  });
  const missing: number[] = [];
  let expenseCents = 0;
  let incomeCents = 0;
  const fingerprint = createHash('sha256').update(toolName);
  const rows = items.map((item, index) => {
    const category = item.categoryId ? c.services.masterData.getCategory(item.categoryId) : undefined;
    const account = item.accountId ? c.services.masterData.getAccount(item.accountId) : undefined;
    if ((item.categoryId && !category) || (item.accountId && !account) || (category && item.type !== null && category.type !== item.type)) {
      throw new AssistantValidationError(`第 ${index + 1} 笔账户或分类无效，请重新核对。`);
    }
    const absent = (['type', 'amountCents', 'categoryId', 'accountId', 'date'] as const).filter((key) => item[key] === null);
    if (absent.length) missing.push(index + 1);
    else c.services.transactions.prepareCreate(item);
    if (item.type === 0) expenseCents += item.amountCents ?? 0;
    if (item.type === 1) incomeCents += item.amountCents ?? 0;
    const match = matches[index];
    fingerprint.update(JSON.stringify({ item, category, account, match }));
    return { ...item, categoryName: category?.name ?? null, accountName: account?.name ?? null, missing: absent,
      possibleDuplicate: !!match && (match.ledger > 0 || match.batch > 1),
      duplicateInLedger: !!match && match.ledger > 0, duplicateInBatch: !!match && match.batch > 1 };
  });
  if (!Number.isSafeInteger(expenseCents) || !Number.isSafeInteger(incomeCents)) throw new AssistantValidationError('合计金额过大，请分批记账。');
  const totalsKnown = items.every((item) => item.type !== null && item.amountCents !== null);
  const warnings: string[] = [];
  if (missing.length) warnings.push(`有 ${missing.length} 笔信息不全，请补齐或取消勾选后重新预览。`);
  if (rows.some((row) => row.possibleDuplicate)) warnings.push('同日、同账户、同方向和同金额仅为疑似重复线索。请逐笔核对，可在调整草案时取消勾选。');
  return {
    toolName, operation: '批量新增账单', summary: `共 ${items.length} 笔普通收支，待核对`, affected: { count: items.length },
    arguments: assistantJsonObject({ items }, '批量收支'),
    values: totalsKnown ? { expenseCents, incomeCents } : {},
    warnings, preview: assistantJsonObject({ rows, missing }, '批量收支预览'), fingerprint: fingerprint.digest('hex'),
  };
}

export const assistantBatchCreateTool: InternalTool = {
  definition: {
    name: toolName, access: 'write',
    description: '一次预览多笔普通支出和普通收入。按原顺序逐笔提供，未知字段留空待用户在草案中补齐。关联退款、工资和转账必须分别处理。',
    inputSchema: { type: 'object', additionalProperties: false, required: ['items'], properties: {
      items: { type: 'array', minItems: 1, maxItems: MAX_BATCH_CREATE_ITEMS, items: { type: 'object', properties: fields, additionalProperties: false } },
    } },
  },
  parseArguments: parseBatch,
  prepare: previewBatch,
  confirm: (context, action) => {
    // Only the server can supply the pending action UUID. Recheck under the outer
    // confirmation transaction so a competing insertion cannot bypass duplicate review.
    const refreshed = previewBatch(context, parseBatch({ items: action['items'] }));
    if (refreshed.fingerprint !== action['__fingerprint']) throw new AssistantActionStaleError();
    if ((refreshed.preview['missing'] as number[]).length) throw new AssistantValidationError('请先补全或取消勾选信息不完整的账单。');
    const result = context.services.transactions.createBatch({ operationId: action['operationId'], items: refreshed.arguments['items'] });
    return { toolName, summary: `已确认入账 ${result.count} 笔。`, data: assistantJsonObject(result, '批量入账结果') };
  },
};
