import { describe, expect, it } from 'vitest';
import { computeSavingsProgress, requireSavingsTarget } from '../src/manual-goal-progress.js';

const target = { targetCents: 300, dueDay: '2028-02-29', reminderDays: 3 };
const midnight = Date.parse('2028-02-29T00:00:00+08:00');
const day = 86_400_000;

describe('manual savings progress', () => {
  it.each([
    [-3 * day - 1, null, 4], [-3 * day, 'soon', 3], [-1, 'soon', 1],
    [0, 'today', 0], [day - 1, 'today', 0], [day, 'overdue', -1],
  ] as const)('uses the Beijing day at offset %i', (offset, reminder, daysLeft) => {
    expect(computeSavingsProgress(target, 100, midnight + offset)).toMatchObject({
      gapCents: 200, progressBasisPoints: 3333, reminder, daysLeft,
    });
  });

  it('distinguishes zero days from off and recomputes after a withdrawal', () => {
    const sameDay = { ...target, reminderDays: 0 };
    expect(computeSavingsProgress(sameDay, 0, midnight - 1).reminder).toBeNull();
    expect(computeSavingsProgress(sameDay, 300, midnight + day).reminder).toBe('achieved');
    expect(computeSavingsProgress(sameDay, 299, midnight).reminder).toBe('today');
    for (const amount of [0, 300, 400]) {
      expect(computeSavingsProgress({ ...target, reminderDays: null }, amount, midnight + day).reminder).toBeNull();
    }
  });

  it('caps the bar but preserves the exact surplus and the final missing cent', () => {
    const max = Number.MAX_SAFE_INTEGER;
    expect(computeSavingsProgress(target, max, midnight)).toMatchObject({
      progressBasisPoints: 10000, gapCents: 0, surplusCents: max - 300, reminder: 'achieved',
    });
    expect(computeSavingsProgress({ ...target, targetCents: max }, max - 1, midnight)).toMatchObject({
      gapCents: 1, progressBasisPoints: 9999, reminder: 'today',
    });
  });

  it('rejects impossible dates and unsafe amounts', () => {
    for (const fields of [{ dueDay: '2027-02-29' }, { dueDay: '2028-13-01' }, { dueDay: '2028-00-01' },
      { targetCents: 0 }, { targetCents: 2 ** 53 }, { reminderDays: 0.5 }]) {
      expect(() => requireSavingsTarget({ ...target, ...fields })).toThrow();
    }
    expect(() => computeSavingsProgress(target, -1, midnight)).toThrow();
  });
});
