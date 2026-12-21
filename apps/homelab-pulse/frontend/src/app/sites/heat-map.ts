import { SiteBucket, SiteHistory } from './sites-contracts';

/** One cell of the drawing; CSS stretches it to the width there is. */
export const CELL = 10;
const GAP = 0.6;
/** So many brightnesses can be told apart. */
export const LEVELS = 8;
/** Fewer steps than this would make a wall of blocks out of a steady site. */
const LEAST_STEPS = 6;

export interface HeatMap {
  columns: number;
  /** The steps that are drawn, the slowest on top. */
  rows: number;
  /** Whether there is an answer among the checks. */
  answered: boolean;
  /** For each brightness the outline of its cells, the faintest first. */
  layers: string[];
  /** The middle answer, broken where a part of the window has none. */
  median: string;
  /** Some of the borders between the steps, with how far down they are in percent. */
  axis: { text: string; top: number }[];
  /** Parts of the window with a failed check, in percent of the width. */
  failures: { left: number; width: number }[];
  /** Parts of the window in which nobody checked, but for the last one while it still goes on. */
  unchecked: { left: number; width: number }[];
}

/** The steps that hold an answer and one on each side: the rest would only be empty space. */
export function stepsInUse(history: SiteHistory): { first: number; last: number } | null {
  const top = history.edges.length;
  let first = Infinity;
  let last = -Infinity;
  for (const bucket of history.buckets) {
    bucket.steps.forEach((count, step) => {
      if (count > 0) {
        first = Math.min(first, step);
        last = Math.max(last, step);
      }
    });
  }
  if (last < 0) return null;
  first = Math.max(0, first - 1);
  last = Math.min(top, last + 1);
  while (last - first + 1 < Math.min(LEAST_STEPS, top + 1)) {
    if (last < top) last++;
    if (last - first + 1 < LEAST_STEPS && first > 0) first--;
  }
  return { first, last };
}

/**
 * Where an answer time lies among the steps: 2.5 is the middle of the third. The steps grow by a
 * ratio, so the place inside one is found the same way.
 */
export function stepPosition(milliseconds: number, edges: readonly number[]): number {
  if (edges.length < 2) return 0;
  const top = edges.length;
  const found = edges.findIndex((edge) => milliseconds < edge);
  const step = found < 0 ? top : found;
  const low = step ? edges[step - 1] : edges[0] ** 2 / edges[1];
  const high = step < top ? edges[step] : edges[top - 1] ** 2 / edges[top - 2];
  const inside = Math.log(Math.max(milliseconds, 0.01) / low) / Math.log(high / low);
  return step + Math.min(1, Math.max(0, inside));
}

/** The brightness of a cell, from 1 to LEVELS: by the root of its share, so that a single answer still shows. */
export function level(count: number, most: number): number {
  if (count <= 0 || most <= 0) return 0;
  return Math.min(LEVELS, Math.max(1, Math.ceil((0.1 + 0.9 * Math.sqrt(count / most)) * LEVELS)));
}

/** One cell of the drawing, a little smaller than its place so that the cells stay apart. */
export function cellPath(column: number, row: number): string {
  const side = CELL - 2 * GAP;
  return `M${round(column * CELL + GAP)} ${round(row * CELL + GAP)}h${side}v${side}h-${side}z`;
}

function round(value: number): number {
  return Math.round(value * 100) / 100;
}

/** Neighbours in one stretch, in percent of the width. */
function stretches(marked: readonly boolean[]): { left: number; width: number }[] {
  const result: { left: number; width: number }[] = [];
  let start = -1;
  for (let index = 0; index <= marked.length; index++) {
    if (marked[index]) {
      if (start < 0) start = index;
    } else if (start >= 0) {
      result.push({
        left: (100 * start) / marked.length,
        width: (100 * (index - start)) / marked.length,
      });
      start = -1;
    }
  }
  return result;
}

/** Some of the borders between the drawn steps, evenly spaced and never so many that they touch. */
function borders(edges: readonly number[], first: number, last: number): HeatMap['axis'] {
  const inner = last - first; // the borders between the drawn steps
  const every = Math.max(1, Math.ceil(inner / 5));
  const axis: HeatMap['axis'] = [];
  for (let step = last; step > first; step -= every) {
    const edge = edges[step - 1];
    axis.push({
      text: edge >= 1000 ? `${Number((edge / 1000).toFixed(1))} s` : `${edge} ms`,
      top: (100 * (last + 1 - step)) / (inner + 1),
    });
  }
  return axis;
}

/** Whether nobody checked in a part of the window that is over: in the last one a check may still come. */
function unchecked({ generatedAt, bucketSeconds }: SiteHistory, bucket: SiteBucket): boolean {
  const over = Date.parse(bucket.startedAt) + bucketSeconds * 1000 <= Date.parse(generatedAt);
  return over && bucket.checks === 0;
}

/** The drawing of one window; null when nobody checked in all of it. */
export function heatMap(history: SiteHistory): HeatMap | null {
  const { buckets, edges } = history;
  if (!buckets.some((bucket) => bucket.checks > 0)) return null;
  const used = stepsInUse(history);
  const { first, last } = used ?? { first: 0, last: LEAST_STEPS - 1 };
  const most = Math.max(...buckets.flatMap((bucket) => bucket.steps));
  const layers = Array.from({ length: LEVELS }, () => '');
  buckets.forEach((bucket, column) =>
    bucket.steps.forEach((count, step) => {
      const bright = level(count, most);
      if (bright) layers[bright - 1] += cellPath(column, last - step);
    }),
  );
  let median = '';
  let drawing = false;
  buckets.forEach((bucket, column) => {
    if (bucket.median === null) {
      drawing = false;
      return;
    }
    const x = round((column + 0.5) * CELL);
    const y = round((last + 1 - stepPosition(bucket.median, edges)) * CELL);
    // A value on its own is a line of no length, which a round pen still draws.
    median += drawing ? `L${x} ${y}` : `M${x} ${y}h0`;
    drawing = true;
  });
  return {
    columns: buckets.length,
    rows: last - first + 1,
    answered: !!used,
    layers,
    median,
    axis: used ? borders(edges, first, last) : [],
    failures: stretches(buckets.map((bucket) => bucket.failed > 0)),
    unchecked: stretches(buckets.map((bucket) => unchecked(history, bucket))),
  };
}

/** All checks of a window, and how many of them failed. */
export function historyTotals(history: SiteHistory): { checks: number; failed: number } {
  return history.buckets.reduce(
    (sum, bucket) => ({ checks: sum.checks + bucket.checks, failed: sum.failed + bucket.failed }),
    { checks: 0, failed: 0 },
  );
}
