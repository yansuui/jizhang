import type { AiConfigService } from './ai-config-service.js';
import type { AiProviderService } from './ai-provider-service.js';
import { AiError, AiResponseInvalidError } from './ai-types.js';
import type { BudgetSuggestionService } from './budget-suggestion-service.js';

function invalid(): never {
  throw new AiError(502, 'AI_RESPONSE_INVALID', '无法核对 AI 选出的预算方案。');
}

export async function recommendBudget(
  service: BudgetSuggestionService,
  config: AiConfigService,
  provider: AiProviderService,
  body: Record<string, unknown>,
) {
  const page = service.confirmed(body);
  const { options, floorCents, usedCents, categoryTotalCents, fixedCents, goalCapCents } = page;
  const focuses = ['history'];
  if (fixedCents) focuses.push('fixed');
  if (categoryTotalCents) focuses.push('categories');
  if (usedCents) focuses.push('spent');
  if (goalCapCents !== null) focuses.push('savings');
  const stored = config.getStoredOrThrow();
  let raw: unknown;
  try {
    raw = await provider.complete(stored, config.getSecretOrThrow(stored), {
      input: '选择本月预算方案和一项核对依据，仅返回 choice 和 focus。',
      feature: 'budget-suggestions',
      model: stored.model,
      today: page.asOfDay,
      categories: [],
      accounts: [],
      facts: {
        currentCents: page.budgetRevision ? page.totalCents : null,
        expenses: page.history.map((item) => item.expenseCents),
        usedCents,
        categoryTotalCents,
        fixedCents,
        floorCents,
        goalCapCents,
        options,
        focuses,
      },
      responseSchema: {
        type: 'object',
        required: ['choice', 'focus'],
        additionalProperties: false,
        properties: {
          choice: { type: 'string', enum: options.map((item) => item.choice) },
          focus: { type: 'string', enum: focuses },
        },
      },
    });
    if (typeof raw === 'string') raw = JSON.parse(raw);
  } catch (error) {
    if (error instanceof SyntaxError || error instanceof AiResponseInvalidError) invalid();
    throw error;
  }
  if (
    !raw ||
    typeof raw !== 'object' ||
    Object.keys(raw).length !== 2 ||
    !('choice' in raw) ||
    !('focus' in raw)
  )
    invalid();
  const { choice, focus } = raw;
  if (
    !options.some((item) => item.choice === choice) ||
    typeof focus !== 'string' ||
    !focuses.includes(focus)
  )
    invalid();
  // Network work is outside the read transaction. Recheck the same facts after it completes.
  service.confirmed(body);
  return { userId: page.userId, revision: page.revision, choice, focus };
}
