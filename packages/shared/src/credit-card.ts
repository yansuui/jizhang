/** Beijing calendar dates. The day of the statement is included in full. */
const DAY = 86_400_000;
const OFFSET = 8 * 3_600_000;

export interface CreditCardSettings {
  statementDay: number;
  dueDay: number;
  /** Null disables in-app reminders, zero starts on the due date. */
  reminderDays: number | null;
}

export interface CreditCardFlow {
  date: number;
  /** Signed change in the account balance, using the ordinary ledger flow rules. */
  flowCents: number;
  kind: 'transfer' | 'refund' | 'other';
}

export interface CreditCardStatement {
  statementDate: string;
  dueDate: string;
  daysUntilDue: number;
  billedCents: number;
  paidCents: number;
  refundCents: number;
  otherCreditCents: number;
  remainingCents: number;
}

function within(value: unknown, min: number, max: number): value is number {
  return typeof value === 'number' && Number.isInteger(value) && min <= value && value <= max;
}

export function isCreditCardSettings(value: unknown): value is CreditCardSettings {
  if (!value || typeof value !== 'object' || Array.isArray(value)) return false;
  const fields = value as Record<string, unknown>;
  return within(fields.statementDay, 1, 31) && within(fields.dueDay, 1, 31)
    && (fields.reminderDays === null || within(fields.reminderDays, 0, 14));
}

function integer(value: number): bigint {
  if (!Number.isSafeInteger(value)) throw new RangeError('信用卡记录的金额或时间无效。');
  return BigInt(value);
}

function cents(value: bigint): number {
  const result = Number(value);
  if (!Number.isSafeInteger(result)) throw new RangeError('信用卡金额超出安全整数分范围。');
  return result;
}

// Dates below represent civil midnights on a UTC calendar, independent of the host time zone.
function dayOf(epoch: number): number {
  integer(epoch);
  return Math.floor((epoch + OFFSET) / DAY) * DAY;
}

function label(day: number): string {
  return new Date(day).toISOString().slice(0, 10);
}

/** First occurrence on or after the given date. Clamp each month independently. */
function onOrAfter(day: number, requested: number): number {
  const date = new Date(day);
  const year = date.getUTCFullYear();
  const month = date.getUTCMonth();
  const clamped = (m: number) => Math.min(Date.UTC(year, m, requested), Date.UTC(year, m + 1, 0));
  const candidate = clamped(month);
  return candidate < day ? clamped(month + 1) : candidate;
}

/** Re-evaluate the configured day each month, including after short months. */
export function cardCycles(settings: CreditCardSettings, start: number, count: number) {
  if (!isCreditCardSettings(settings) || !Number.isInteger(count) || count < 1 || count > 60) {
    throw new RangeError('信用卡账期无效。');
  }
  let day = dayOf(start);
  return Array.from({ length: count }, () => {
    const close = onOrAfter(day, settings.statementDay);
    day = close + DAY;
    return {
      statementDate: label(close), dueDate: label(onOrAfter(day, settings.dueDay)), closeAt: day - OFFSET - 1,
    };
  });
}

/**
 * Reconstruct each new statement amount once. Credits settle undated opening debt, then
 * the oldest outstanding statements, then the open cycle. Excess carries forward. Do
 * not re-bill arrears, manufacture a due date for the opening balance, or count future
 * transfers as payments. Skip cycles with no debt at closing.
 */
export function computeCreditCard(
  settings: CreditCardSettings, initialBalanceCents: number, flows: readonly CreditCardFlow[], now: number,
) {
  if (!isCreditCardSettings(settings)) throw new RangeError('信用卡账单日、还款日或提醒天数无效。');
  const today = dayOf(now);
  const next = onOrAfter(today, settings.statementDay);
  const due = (close: number) => onOrAfter(close + DAY, settings.dueDay);
  const statements: CreditCardStatement[] = [];
  const initial = integer(initialBalanceCents);
  let opening = initial < 0n ? -initial : 0n;
  // Positive means a credit on the account. Negative means unbilled debt.
  let open = initial > 0n ? initial : 0n;
  let oldest = 0;
  let close: number | undefined;
  let futureNet = 0n;
  let futureCount = 0;

  function issue() {
    if (close === undefined || open >= 0n) return;
    const payment = due(close);
    const billedCents = cents(-open);
    statements.push({
      statementDate: label(close), dueDate: label(payment), daysUntilDue: (payment - today) / DAY,
      billedCents, remainingCents: billedCents, paidCents: 0, refundCents: 0, otherCreditCents: 0,
    });
    open = 0n;
  }

  // Stable attribution for records with the same millisecond, even across SQLite query plans.
  const priority = { transfer: 0, refund: 1, other: 2 };
  const entries = [...flows].sort((a, b) => a.date - b.date || priority[a.kind] - priority[b.kind]);
  for (const entry of entries) {
    const day = dayOf(entry.date);
    let amount = integer(entry.flowCents);
    if (entry.date > now) {
      futureNet += amount;
      futureCount++;
      continue;
    }
    if (close === undefined || day > close) {
      issue();
      close = onOrAfter(day, settings.statementDay);
    }
    if (amount > 0n && opening > 0n) {
      const applied = amount < opening ? amount : opening;
      opening -= applied;
      amount -= applied;
    }
    while (amount > 0n && oldest < statements.length) {
      const item = statements[oldest]!;
      const applied = Math.min(item.remainingCents, cents(amount));
      item.remainingCents -= applied;
      if (entry.kind === 'transfer') item.paidCents += applied;
      else if (entry.kind === 'refund') item.refundCents += applied;
      else item.otherCreditCents += applied;
      if (!item.remainingCents) oldest++;
      amount -= BigInt(applied);
    }
    open += amount;
  }
  if (close !== undefined && close < today) issue();

  const outstanding = statements.slice(oldest);
  const total = (items: CreditCardStatement[]) => items.reduce((sum, item) => sum + BigInt(item.remainingCents), 0n);
  const issued = total(outstanding);
  const first = outstanding[0];
  const reminder = first && settings.reminderDays !== null && first.daysUntilDue <= settings.reminderDays
    ? first.statementDate : null;
  return {
    nextStatementDate: label(next), nextDueDate: label(due(next)), reminder,
    dueCents: cents(issued), overdueCents: cents(total(outstanding.filter(item => item.daysUntilDue < 0))),
    openingDueCents: cents(opening), unbilledCents: cents(open < 0n ? -open : 0n),
    creditCents: cents(open > 0n ? open : 0n),
    futureCount, futureNetCents: cents(futureNet), balanceCents: cents(open - issued - opening + futureNet),
    statements: statements.reverse(),
  };
}
