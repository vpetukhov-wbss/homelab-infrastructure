import { describe, expect, it } from 'vitest';
import { SparkPoint, evenPoints, recentPoints, sparkShape } from './spark-line';

const at = (x: number, value: number | null): SparkPoint => ({ x, value });

describe('A small line', () => {
  it('places the checks by when they were made', () => {
    const points = recentPoints({
      at: '2026-12-21T12:00:00Z',
      secondsBefore: [900, 450, 0],
      milliseconds: [40, null, 60],
    });
    expect(points).toEqual([at(0, 40), at(0.5, null), at(1, 60)]);
    expect(recentPoints(null)).toEqual([]);
    expect(evenPoints([1, 2, 3])).toEqual([at(0, 1), at(0.5, 2), at(1, 3)]);
    expect(evenPoints([1])).toEqual([at(1, 1)]);
  });

  it('draws no line through a missing answer, and shows where it is missing', () => {
    const shape = sparkShape(
      [at(0, 40), at(0.25, 50), at(0.5, null), at(0.75, 50), at(1, 40)],
      true,
    );
    expect(shape.line.match(/M/g)).toHaveLength(2);
    expect(shape.missed).toBe('M112.5 0H187.5V46H112.5z');
    expect(shape.end?.left).toBe(100);
  });

  it('draws no line through a pause in which nobody checked', () => {
    const points = [at(0, 40), at(0.02, 41), at(0.5, 40), at(0.52, 41)];
    expect(sparkShape(points, true, 0.07).line.match(/M/g)).toHaveLength(2);
    expect(sparkShape(points, true).line.match(/M/g)).toHaveLength(1);
    expect(sparkShape(points, true, 0.07).missed).toBe('');
  });

  it('shows an answer that stands alone', () => {
    expect(sparkShape([at(0.9, null), at(1, 40)], true).line).toMatch(/^M300 [\d.]+h0$/);
  });

  it('ends in no dot when the newest check has no answer', () => {
    const shape = sparkShape([at(0.9, 40), at(0.95, null), at(1, null)], true);
    expect(shape.end).toBeNull();
    expect(shape.missed).toBe('M277.5 0H300V46H277.5z');
  });

  it('is nothing without readings', () => {
    expect(sparkShape([], false)).toEqual({ line: '', area: '', missed: '', end: null });
  });

  it('stays inside the drawing, from zero or not', () => {
    for (const fromZero of [true, false]) {
      const { line } = sparkShape(evenPoints([0, 3, 900, 0.2]), fromZero);
      const heights = [...line.matchAll(/ ([\d.-]+)/g)].map((match) => Number(match[1]));
      expect(Math.min(...heights)).toBeGreaterThanOrEqual(0);
      expect(Math.max(...heights)).toBeLessThanOrEqual(46);
    }
  });
});
