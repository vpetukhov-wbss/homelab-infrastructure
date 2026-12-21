import { ChangeDetectionStrategy, Component, computed, input } from '@angular/core';
import { SiteRecent } from './sites-contracts';

const WIDTH = 300;
const HEIGHT = 46;

export interface SparkPoint {
  /** From 0, the oldest, to 1, now. */
  x: number;
  /** Null: the check failed. */
  value: number | null;
}

export interface SparkShape {
  line: string;
  area: string;
  /** Where answers are missing: one field for each stretch without any. */
  missed: string;
  /** The newest value, in percent of the drawing. */
  end: { left: number; top: number } | null;
}

/** The checks of the last quarter of an hour by when they were made, so that a pause shows as one. */
export function recentPoints(recent: SiteRecent | null): SparkPoint[] {
  return (
    recent?.secondsBefore.map((seconds, index) => ({
      x: 1 - Math.min(900, Math.max(0, seconds)) / 900,
      value: recent.milliseconds[index] ?? null,
    })) ?? []
  );
}

/** Readings taken at a steady pace. */
export function evenPoints(values: readonly number[]): SparkPoint[] {
  return values.map((value, index) => ({
    x: values.length > 1 ? index / (values.length - 1) : 1,
    value,
  }));
}

function round(value: number): number {
  return Math.round(value * 10) / 10;
}

/**
 * The line through the values. It is broken where an answer is missing and where nobody looked for
 * longer than `pause` (a share of the width): nothing is drawn that was not measured.
 */
export function sparkShape(
  points: readonly SparkPoint[],
  fromZero: boolean,
  pause = Infinity,
): SparkShape {
  const values = points.flatMap((point) => (point.value === null ? [] : [point.value]));
  const low = fromZero ? 0 : Math.min(...values) * 0.85;
  const high = Math.max(...values) * 1.05;
  const place = (x: number) => round(x * WIDTH);
  const height = (value: number) =>
    round(high > low ? HEIGHT - 3 - ((value - low) / (high - low)) * (HEIGHT - 8) : HEIGHT - 3);

  let line = '';
  let area = '';
  let stretch: { x: number; y: number }[] = [];
  let before: SparkPoint | undefined;
  const close = () => {
    if (stretch.length) {
      const steps = stretch.map((point) => `${point.x} ${point.y}`).join('L');
      // A value on its own is a line of no length, which a round pen still draws.
      line += `M${steps}${stretch.length === 1 ? 'h0' : ''}`;
      if (stretch.length > 1) {
        area += `M${steps}L${stretch.at(-1)!.x} ${HEIGHT}L${stretch[0].x} ${HEIGHT}z`;
      }
    }
    stretch = [];
  };
  for (const point of points) {
    if (before && point.x - before.x > pause) close();
    if (point.value === null) close();
    else stretch.push({ x: place(point.x), y: height(point.value) });
    before = point;
  }
  close();
  const newest = points.at(-1);
  return {
    line,
    area,
    missed: missedFields(points, place),
    end:
      newest?.value == null
        ? null
        : { left: newest.x * 100, top: (100 * height(newest.value)) / HEIGHT },
  };
}

/** A field reaches half the way to the answers on both sides, so that a single one can be seen too. */
function missedFields(points: readonly SparkPoint[], place: (x: number) => number): string {
  let fields = '';
  let start: number | null = null;
  points.forEach((point, index) => {
    if (point.value !== null) return;
    const next = points[index + 1];
    const before = points[index - 1];
    start ??= before ? (before.x + point.x) / 2 : point.x;
    if (next?.value === null) return;
    const end = next ? (point.x + next.x) / 2 : point.x;
    fields += `M${place(start)} 0H${place(end)}V${HEIGHT}H${place(start)}z`;
    start = null;
  });
  return fields;
}

/** A small line without axes; the number it leads to stands beside it. */
@Component({
  selector: 'app-spark-line',
  template: `
    @let drawn = shape();
    <svg [attr.viewBox]="viewBox" preserveAspectRatio="none" aria-hidden="true">
      <path class="missed" [attr.d]="drawn.missed" />
      <path class="area" [attr.d]="drawn.area" />
      <path class="line" [attr.d]="drawn.line" />
    </svg>
    @if (drawn.end; as end) {
      <span class="end" [style.left.%]="end.left" [style.top.%]="end.top"></span>
    }
  `,
  styles: `
    :host {
      position: relative;
      display: block;
      height: 46px;
      margin-right: 5px;
      color: var(--mint);
    }
    svg {
      display: block;
      width: 100%;
      height: 100%;
      overflow: visible;
    }
    path {
      fill: none;
      stroke-linecap: round;
      stroke-linejoin: round;
      vector-effect: non-scaling-stroke;
    }
    .area {
      fill: currentColor;
      opacity: 0.1;
    }
    .line {
      stroke: currentColor;
      stroke-width: 1.75;
    }
    .missed {
      fill: #dc3c3d;
      opacity: 0.32;
    }
    .end {
      position: absolute;
      width: 8px;
      height: 8px;
      margin: -4px 0 0 -4px;
      border-radius: 50%;
      background: currentColor;
      box-shadow: 0 0 0 2px var(--card);
    }
  `,
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class SparkLine {
  readonly points = input.required<readonly SparkPoint[]>();
  readonly fromZero = input(false);
  /** The longest pause the line still crosses, as a share of the width. */
  readonly pause = input(Infinity);
  protected readonly viewBox = `0 0 ${WIDTH} ${HEIGHT}`;
  protected readonly shape = computed(() =>
    sparkShape(this.points(), this.fromZero(), this.pause()),
  );
}
