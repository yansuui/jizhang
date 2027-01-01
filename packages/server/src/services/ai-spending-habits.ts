import type { AiConfigService } from './ai-config-service.js';
import type { AiProviderService } from './ai-provider-service.js';
import { AiError, AiResponseInvalidError } from './ai-types.js';
import type { SpendingHabitsService } from './spending-habits-service.js';
import { ValidationError } from './transaction-errors.js';

type Report = ReturnType<SpendingHabitsService['confirmed']>;
type Group = Report['total'];

// Rank only verifiable changes. No user text, merchant, date, internal ID or transaction leaves the ledger.
function candidate(group: Group, dimension: string) {
  const change = group.change;
  if (!change) return [];
  const focus = [];
  if (change.weeklyHundredths) focus.push('frequency');
  if (change.averageCents) focus.push('average');
  if (change.amountCents) focus.push('amount');
  if (change.weeklyHundredths && change.averageCents) focus.push('combined');
  if (!focus.length) return [];
  return [
    {
      groupId: group.id,
      dimension,
      focus,
      current: group.current,
      previous: group.previous,
      change,
    },
  ];
}

function choices(report: Report) {
  const categories = report.categories
    .flatMap((group) => candidate(group, 'category'))
    .sort((a, b) => Math.abs(b.change.amountCents) - Math.abs(a.change.amountCents))
    .slice(0, 10);
  return [
    ...candidate(report.total, 'all'),
    ...categories,
    ...report.slots.flatMap((group) => candidate(group, group.id)),
  ];
}

const schema = {
  type: 'object',
  required: ['picks'],
  additionalProperties: false,
  properties: {
    picks: {
      type: 'array',
      minItems: 1,
      maxItems: 3,
      items: {
        type: 'object',
        additionalProperties: false,
        required: ['id', 'focus', 'review'],
        properties: {
          id: { type: 'string' },
          focus: { enum: ['frequency', 'average', 'amount', 'combined'] },
          review: { enum: ['dates', 'large', 'repeat'] },
        },
      },
    },
  },
};

function invalid(): never {
  throw new AiError(502, 'AI_RESPONSE_INVALID', '无法核对 AI 选出的消费变化。');
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

/** Only return validated references. All figures, directions and prompts for review are rendered from known facts. */
function validate(raw: unknown, options: ReturnType<typeof choices>) {
  if (typeof raw === 'string') {
    try {
      raw = JSON.parse(raw);
    } catch {
      invalid();
    }
  }
  if (
    !isRecord(raw) ||
    Object.keys(raw).length !== 1 ||
    !Array.isArray(raw.picks) ||
    raw.picks.length === 0 ||
    raw.picks.length > 3
  )
    invalid();
  const seen = new Set<string>();
  return raw.picks.map((pick: unknown) => {
    if (!isRecord(pick) || Object.keys(pick).length !== 3) invalid();
    const { id, focus, review } = pick;
    const option = options.find((_, index) => id === 'g' + index);
    if (
      !option ||
      seen.has(option.groupId) ||
      typeof focus !== 'string' ||
      !option.focus.includes(focus) ||
      (review !== 'dates' && review !== 'large' && review !== 'repeat')
    )
      invalid();
    seen.add(option.groupId);
    return { groupId: option.groupId, focus, review };
  });
}

export async function analyzeSpendingHabits(
  service: SpendingHabitsService,
  config: AiConfigService,
  provider: AiProviderService,
  body: Record<string, unknown>,
) {
  const report = service.confirmed(body);
  const options = choices(report);
  if (!options.length) throw new ValidationError('没有符合对比条件的消费变化，请查看基础统计。');
  const stored = config.getStoredOrThrow();
  const context = {
    input: '按核对价值选择消费习惯变化和复核角度。',
    categories: [],
    accounts: [],
    model: stored.model,
    today: new Date(report.window.calculatedAt + 8 * 3_600_000).toISOString().slice(0, 10),
    responseSchema: schema,
    feature: 'spending-habits' as const,
    facts: {
      days: report.current.days,
      previousDays: report.previous.days,
      groups: options.map(({ dimension, current, previous, change, focus }, index) => ({
        id: 'g' + index,
        dimension,
        current,
        previous,
        change,
        focus,
      })),
    },
  };
  let raw: unknown;
  try {
    raw = await provider.complete(stored, config.getSecretOrThrow(stored), context);
  } catch (error) {
    if (error instanceof AiResponseInvalidError) invalid();
    throw error;
  }
  const picks = validate(raw, options);
  // Do not hold a SQLite transaction across the network or attach stale picks to edited bills.
  service.confirmed(body);
  return { userId: report.userId, revision: report.revision, picks };
}
