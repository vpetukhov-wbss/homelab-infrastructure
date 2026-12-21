import { SiteRecent } from './sites-contracts';

/** The lanes show the last five minutes; the receiver sends fifteen. */
export const LANE_SECONDS = 300;
/** The height of one lane, in CSS pixels. */
export const LANE_HEIGHT = 34;
/** Room for a dot at the "now" line. */
export const LANE_MARGIN = 10;

export interface LaneDot {
  /** When the check was made, by the receiver's clock: what a dot is known by from one answer to the next. */
  time: number;
  /** Its age in seconds when the receiver answered. */
  age: number;
  /** Null: it failed. */
  milliseconds: number | null;
}

/** The checks of one site as dots, oldest first. Ages come from the receiver's clock alone. */
export function laneDots(recent: SiteRecent | null, generatedAt: string): LaneDot[] {
  const answered = Date.parse(generatedAt);
  const newest = Date.parse(recent?.at ?? '');
  if (!recent || Number.isNaN(answered) || Number.isNaN(newest)) return [];
  const behind = Math.max(0, (answered - newest) / 1000);
  return recent.secondsBefore.map((seconds, index) => ({
    time: newest - seconds * 1000,
    age: behind + seconds,
    milliseconds: recent.milliseconds[index] ?? null,
  }));
}

/** Where a check of this age stands in a lane this wide. Left of zero it has left the window. */
export function laneX(age: number, width: number): number {
  const now = width - LANE_MARGIN;
  return now - (age / LANE_SECONDS) * now;
}

/** A dot grows with the time the answer took, by the root of it: a slow one stands out and still fits. */
export function dotRadius(milliseconds: number): number {
  return 2.6 + Math.min(4.2, Math.sqrt(Math.max(0, milliseconds)) / 4.5);
}

/** On a narrow lane the dots would cover their neighbours, so all of them shrink alike. */
export function dotScale(width: number, everySeconds: number): number {
  const apart = laneX(0, width) - laneX(everySeconds, width);
  return Math.min(1, Math.max(0.45, apart / 12));
}

/** The dot nearest to a point of its lane, within reach of a pointer; null when there is none. */
export function nearestDot(
  dots: readonly LaneDot[],
  x: number,
  width: number,
  heldSeconds: number,
  reach = 16,
): LaneDot | null {
  let best: LaneDot | null = null;
  let distance = reach;
  for (const dot of dots) {
    const away = Math.abs(laneX(dot.age + heldSeconds, width) - x);
    if (away <= distance) {
      distance = away;
      best = dot;
    }
  }
  return best;
}

/** The dots that are still inside the window. */
export function dotsInWindow(dots: readonly LaneDot[], heldSeconds: number): LaneDot[] {
  return dots.filter((dot) => dot.age + heldSeconds <= LANE_SECONDS);
}

/** What a lane says in words, for those who do not see the dots. */
export function laneText(dots: readonly LaneDot[], heldSeconds: number): string {
  const shown = dotsInWindow(dots, heldSeconds);
  if (!shown.length) return 'no checks in the last five minutes';
  const failed = shown.filter((dot) => dot.milliseconds === null).length;
  const checks = `${shown.length} ${shown.length === 1 ? 'check' : 'checks'} in the last five minutes`;
  return failed ? `${checks}, ${failed} failed` : `${checks}, all answered`;
}
