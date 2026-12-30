import { describe, expect, it } from 'vitest';
import { computeCreditCard, type CreditCardFlow, type CreditCardSettings } from '../src/credit-card.js';

const at = (date: string) => Date.parse(date + '+08:00');
const entry = (day: string, flowCents: number, kind: CreditCardFlow['kind'] = 'other'): CreditCardFlow =>
  ({ date: at(day + 'T12:00:00'), flowCents, kind });
const defaults = { statementDay: 25, dueDay: 10, reminderDays: 3 };
const read = (flows: CreditCardFlow[], day: string, changes: Partial<CreditCardSettings> = {}, opening = 0) =>
  computeCreditCard({ ...defaults, ...changes }, opening, flows, at(day + 'T12:00:00'));

describe('credit card calendar and repayments', () => {
  it('includes the whole Beijing statement day and closes at the next midnight across a year', () => {
    const midnight = at('2027-01-01T00:00:00');
    const flows: CreditCardFlow[] = [
      { date: midnight, flowCents: -99, kind: 'other' },
      { date: midnight - 1, flowCents: -801, kind: 'other' },
    ];
    const settings = { ...defaults, statementDay: 31 };
    expect(computeCreditCard(settings, 0, flows, midnight - 1)).toMatchObject({
      statements: [], unbilledCents: 801, nextStatementDate: '2026-12-31', futureCount: 1, futureNetCents: -99,
    });
    expect(computeCreditCard(settings, 0, flows, midnight)).toMatchObject({
      dueCents: 801, unbilledCents: 99, nextStatementDate: '2027-01-31', balanceCents: -900,
      statements: [{ statementDate: '2026-12-31', dueDate: '2027-01-10', daysUntilDue: 9 }],
    });
  });

  it.each([
    ['2028-02-29', 31, 5, '2028-02-29', '2028-03-05'],
    ['2026-02-28', 30, 31, '2026-02-28', '2026-03-31'],
    ['2026-01-10', 10, 10, '2026-01-10', '2026-02-10'],
    ['2026-02-01', 2, 31, '2026-02-02', '2026-02-28'],
    ['2026-04-30', 15, 28, '2026-05-15', '2026-05-28'],
  ] as const)('clamps each calendar month and places the due date after %s', (day, statementDay, dueDay, close, due) => {
    expect(read([], day, { statementDay, dueDay })).toMatchObject({ nextStatementDate: close, nextDueDate: due });
  });

  it('allocates partial payments across cycles oldest first without rolling debt into a second bill', () => {
    const result = read([
      entry('2026-09-26', -300), entry('2026-09-27', 1200, 'transfer'),
      entry('2026-08-25', -1000), entry('2026-08-26', -500),
      entry('2026-10-01', 100, 'refund'), entry('2026-10-02', 50),
    ], '2026-10-11');
    expect(result).toMatchObject({
      dueCents: 150, overdueCents: 150, unbilledCents: 300, balanceCents: -450, reminder: '2026-09-25',
      statements: [
        { billedCents: 500, paidCents: 200, refundCents: 100, otherCreditCents: 50, remainingCents: 150 },
        { billedCents: 1000, paidCents: 1000, remainingCents: 0 },
      ],
    });
  });

  it('keeps past due debt visible across empty months, and never treats a future transfer as paid', () => {
    const result = read([entry('2025-10-01', -101), entry('2026-10-12', 101, 'transfer')], '2026-10-11');
    expect(result).toMatchObject({ balanceCents: 0, futureNetCents: 101, dueCents: 101, overdueCents: 101,
      reminder: '2025-10-25', statements: [{ paidCents: 0, remainingCents: 101 }] });
  });

  it('honors the reminder window, due day inclusive, overdue next day and opt-out', () => {
    const flows = [entry('2026-09-13', -6000)];
    expect(read(flows, '2026-10-06').reminder).toBeNull();
    expect(read(flows, '2026-10-07').reminder).toBe('2026-09-25');
    expect(read(flows, '2026-10-09', { reminderDays: 0 }).reminder).toBeNull();
    expect(read(flows, '2026-10-10', { reminderDays: 0 })).toMatchObject({ overdueCents: 0, reminder: '2026-09-25' });
    expect(read(flows, '2026-10-11', { reminderDays: null })).toMatchObject({ overdueCents: 6000, reminder: null });
    expect(read([...flows, entry('2026-10-11', 6000, 'transfer')], '2026-10-11').reminder).toBeNull();
  });

  it('applies early payments, refunds and positive opening balance before billing and carries overpayments', () => {
    const flows = [entry('2026-08-10', -1200), entry('2026-08-11', 300, 'transfer'), entry('2026-08-20', 100, 'refund'),
      entry('2026-09-10', 900, 'transfer'), entry('2026-10-01', -50)];
    expect(read(flows, '2026-10-10', {}, 200)).toMatchObject({
      statements: [{ billedCents: 600, paidCents: 600, refundCents: 0, remainingCents: 0 }],
      creditCents: 250, balanceCents: 250, dueCents: 0, unbilledCents: 0, reminder: null,
    });
  });

  it('never assigns a delinquency date to undated opening debt', () => {
    const flows = [entry('2026-09-01', -100), entry('2026-10-05', 200, 'transfer')];
    expect(read(flows, '2026-10-15', {}, -300)).toMatchObject({
      openingDueCents: 100, overdueCents: 100, statements: [{ paidCents: 0 }], balanceCents: -200,
    });
    expect(read([], '2026-10-15', {}, -300)).toMatchObject({ openingDueCents: 300, overdueCents: 0, reminder: null });
  });

  it('uses deterministic attribution for simultaneous credits', () => {
    const flows = [entry('2026-04-01', -500), entry('2026-05-02', 300, 'refund'), entry('2026-05-02', 400, 'transfer')];
    const result = read(flows, '2026-05-03');
    expect(result.statements[0]).toMatchObject({ paidCents: 400, refundCents: 100, remainingCents: 0 });
    expect(read(flows.reverse(), '2026-05-03')).toEqual(result);
  });

  it('rejects unsafe facts and aggregates before returning a rounded amount', () => {
    expect(() => read([], '2026-09-01', {}, NaN)).toThrow();
    expect(() => read([entry('2026-09-01', -0.1)], '2026-09-02')).toThrow();
    expect(() => read([entry('2026-09-01', -Number.MAX_SAFE_INTEGER), entry('2026-09-02', -1)], '2026-09-26')).toThrow();
    expect(() => read([], '2026-09-01', { statementDay: 0 })).toThrow();
  });
});

it('reconciles every cent across mixed statement days, refunds, transfers and future rows', () => {
  const flows = Array.from({ length: 240 }, (_, index): CreditCardFlow => ({
    date: Date.UTC(2025, 0, index * 3 + 1, 16),
    flowCents: (index * 1723 % 5309) - 2900,
    kind: (['transfer', 'other', 'refund'] as const)[index % 3]!,
  }));
  for (const statementDay of [1, 12, 28, 29, 30, 31]) {
    for (const opening of [-4333, 0, 12700]) {
      const result = read(flows, '2026-10-21', { statementDay }, opening);
      expect(result.balanceCents).toBe(flows.reduce((sum, flow) => sum + flow.flowCents, opening));
      expect(result.dueCents).toBe(result.statements.reduce((sum, item) => sum + item.remainingCents, 0));
      for (const item of result.statements) {
        expect(item.billedCents).toBe(item.remainingCents + item.paidCents + item.refundCents + item.otherCreditCents);
        expect(item.dueDate > item.statementDate).toBe(true);
      }
    }
  }
});
