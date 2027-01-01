import type { StatsReportPeriod } from '@jizhang/shared';
import { ValidationError } from './transaction-errors.js';

/** Every report and its drill-down must interpret period fields and exact IDs identically. */
export function statsFilter(query: Record<string, unknown>) {
  const kind = query['kind'];
  if (kind !== 'month' && kind !== 'last30' && kind !== 'custom' && kind !== 'year') {
    throw new ValidationError('kind must be month, last30, custom or year.');
  }
  const fields = { month: ['month'], year: ['year'], last30: [], custom: ['start', 'end'] };
  const allowed = new Set(['kind', 'accountId', ...fields[kind]]);
  for (const [field, value] of Object.entries(query)) {
    if (!allowed.has(field) || typeof value !== 'string' || value.trim() === '') {
      throw new ValidationError('Unexpected, empty or repeated statistics filter.');
    }
  }
  const { accountId, month, year, start, end } = query as Record<string, string>;
  if (accountId !== undefined && accountId.length > 128) {
    throw new ValidationError('accountId must be a single non-empty exact ID.');
  }
  const period: StatsReportPeriod =
    kind === 'custom'
      ? { kind, start: start ?? '', end: end ?? '' }
      : kind === 'month'
        ? { kind, month }
        : kind === 'year'
          ? { kind, year }
          : { kind };
  return { period, accountId };
}
