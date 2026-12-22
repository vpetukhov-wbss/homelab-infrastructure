import { describe, expect, it } from 'vitest';
import {
  LEVELS,
  cellPath,
  heatMap,
  historyTotals,
  level,
  stepPosition,
  stepsInUse,
} from './heat-map';
import { SiteBucket, SiteHistory } from './sites-contracts';

const edges = [5, 8, 11, 17, 25, 38, 57, 85, 130, 190, 290, 430, 650, 1000, 2000];

/** One part of the window: how many answers fell in which step, and how many checks failed. */
function bucket(counts: Record<number, number>, median: number | null, failed = 0): SiteBucket {
  const steps = Array.from({ length: edges.length + 1 }, (_, step) => counts[step] ?? 0);
  return {
    startedAt: '2026-12-21T11:00:00Z',
    checks: steps.reduce((sum, count) => sum + count, failed),
    failed,
    steps,
    median,
    p90: median,
    requests: null,
  };
}

const unchecked = bucket({}, null);

function history(...buckets: SiteBucket[]): SiteHistory {
  return {
    schemaVersion: 1,
    generatedAt: '2026-12-21T12:00:00Z',
    alias: 'first',
    window: '1h',
    bucketSeconds: 60,
    edges,
    buckets,
  };
}

describe('The steps that are drawn', () => {
  it('are those with an answer and one on each side', () => {
    expect(stepsInUse(history(bucket({ 4: 2, 9: 1 }, 20)))).toEqual({ first: 3, last: 10 });
  });

  it('are never so few that a steady site becomes a wall of blocks', () => {
    expect(stepsInUse(history(bucket({ 6: 4 }, 50)))).toEqual({ first: 4, last: 9 });
  });

  it('stop at the first and at the last step there is', () => {
    expect(stepsInUse(history(bucket({ 0: 4 }, 2)))).toEqual({ first: 0, last: 5 });
    expect(stepsInUse(history(bucket({ 15: 4 }, 9000)))).toEqual({ first: 10, last: 15 });
    expect(stepsInUse(history(bucket({ 0: 1, 15: 1 }, 2)))).toEqual({ first: 0, last: 15 });
  });

  it('are none without an answer', () => {
    expect(stepsInUse(history(unchecked, bucket({}, null, 3)))).toBeNull();
  });
});

describe('The place of an answer time', () => {
  it('is a whole number on a border and grows evenly between two', () => {
    expect(stepPosition(5, edges)).toBe(1);
    expect(stepPosition(2000, edges)).toBe(15);
    expect(stepPosition(Math.sqrt(25 * 38), edges)).toBeCloseTo(5.5);
  });

  it('stays in the first and in the last step however fast or slow it was', () => {
    expect(stepPosition(0, edges)).toBe(0);
    expect(stepPosition(4.9, edges)).toBeGreaterThan(0.9);
    expect(stepPosition(60_000, edges)).toBe(16);
  });
});

describe('The map', () => {
  it('puts each count in the column of its time and the row of its step, the slowest on top', () => {
    // Steps 3 to 8 are drawn, so step 5 is in the fourth row from the top and step 6 in the third.
    const map = heatMap(history(unchecked, bucket({ 5: 4, 6: 1 }, 30), bucket({ 6: 4 }, 45)))!;
    expect({ columns: map.columns, rows: map.rows }).toEqual({ columns: 3, rows: 6 });
    expect(map.layers[LEVELS - 1]).toBe(cellPath(1, 3) + cellPath(2, 2));
    expect(map.layers[level(1, 4) - 1]).toBe(cellPath(1, 2));
    expect(map.layers.filter(Boolean)).toHaveLength(2);
  });

  it('keeps every cell inside its own place', () => {
    expect(cellPath(0, 0)).toBe('M0.6 0.6h8.8v8.8h-8.8z');
    expect(cellPath(2, 1)).toBe('M20.6 10.6h8.8v8.8h-8.8z');
  });

  it('shows a single answer among many, and the most as the brightest', () => {
    expect(level(0, 40)).toBe(0);
    expect(level(1, 100_000)).toBe(1);
    expect(level(1, 4)).toBeGreaterThan(level(1, 40));
    expect(level(40, 40)).toBe(LEVELS);
  });

  it('breaks the middle line where there is no answer', () => {
    const map = heatMap(
      history(bucket({ 5: 4 }, 38), bucket({ 5: 4 }, 38), unchecked, bucket({ 5: 4 }, 38)),
    )!;
    expect(map.median).toBe('M5 30h0L15 30M35 30h0');
  });

  it('marks failed checks and times without any, each in one stretch', () => {
    const map = heatMap(
      history(unchecked, unchecked, bucket({ 5: 3 }, 30, 1), bucket({}, null, 4)),
    )!;
    expect(map.unchecked).toEqual([{ left: 0, width: 50 }]);
    expect(map.failures).toEqual([{ left: 50, width: 50 }]);
    expect(map.answered).toBe(true);
  });

  it('does not call the part that still goes on unchecked: its first check may be on the way', () => {
    const going = { ...unchecked, startedAt: '2026-12-21T11:59:30Z' };
    const map = heatMap(history(unchecked, bucket({ 5: 4 }, 38), going, going))!;
    expect(map.unchecked).toEqual([{ left: 0, width: 25 }]);
  });

  it('names borders between the drawn steps, evenly apart', () => {
    const map = heatMap(history(bucket({ 5: 4 }, 30), bucket({ 12: 1 }, 600)))!;
    expect(map.axis.map((mark) => mark.text)).toEqual([
      '650 ms',
      '290 ms',
      '130 ms',
      '57 ms',
      '25 ms',
    ]);
    expect(map.axis.map((mark) => mark.top)).toEqual([10, 30, 50, 70, 90]);
    expect(heatMap(history(bucket({ 14: 1, 15: 1 }, 2000)))!.axis[0].text).toBe('2 s');
  });

  it('is empty of answers when every check failed, and is nothing when nobody checked', () => {
    const failed = heatMap(history(bucket({}, null, 4), unchecked))!;
    expect(failed).toMatchObject({ answered: false, median: '', axis: [] });
    expect(failed.layers.join('')).toBe('');
    expect(failed.failures).toEqual([{ left: 0, width: 50 }]);
    expect(heatMap(history(unchecked, unchecked))).toBeNull();
    expect(heatMap(history())).toBeNull();
  });

  it('adds up the checks of the window', () => {
    expect(
      historyTotals(history(bucket({ 5: 3 }, 30, 1), unchecked, bucket({ 6: 4 }, 45))),
    ).toEqual({
      checks: 8,
      failed: 1,
    });
  });
});
