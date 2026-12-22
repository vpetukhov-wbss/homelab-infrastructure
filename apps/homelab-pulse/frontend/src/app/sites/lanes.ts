import { SiteRecent, SiteResult, SiteTraffic, SiteVisitor, siteResults } from './sites-contracts';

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

/** A visitor's request: when the edge answered it, by the edge's clock. */
export interface LaneRequest extends LaneDot {
  result: SiteResult;
  from: SiteVisitor;
  visit: boolean;
  country: string | null;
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

/** The requests of one site, oldest first; none ages below nothing when the clocks differ a little. */
export function laneRequests(
  traffic: SiteTraffic | null | undefined,
  generatedAt: string,
): LaneRequest[] {
  const answered = Date.parse(generatedAt);
  if (!traffic || Number.isNaN(answered)) return [];
  return traffic.recent.map(({ at, result, milliseconds, from, visit, country }) => {
    const time = Date.parse(at);
    return {
      time,
      age: Math.max(0, (answered - time) / 1000),
      milliseconds,
      result,
      from,
      visit,
      country,
    };
  });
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
export function nearestDot<T extends LaneDot>(
  dots: readonly T[],
  x: number,
  width: number,
  heldSeconds: number,
  reach = 16,
): T | null {
  let best: T | null = null;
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
export function dotsInWindow<T extends LaneDot>(dots: readonly T[], heldSeconds: number): T[] {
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

/** The same of the requests: how many came, and how they were answered when not all were. */
export function requestsText(requests: readonly LaneRequest[], heldSeconds: number): string {
  const shown = dotsInWindow(requests, heldSeconds);
  if (!shown.length) return 'no requests in the last five minutes';
  const asked = `${shown.length} ${shown.length === 1 ? 'request' : 'requests'} in the last five minutes`;
  const ways = siteResults
    .map((result) => ({ result, count: shown.filter((item) => item.result === result).length }))
    .filter((way) => way.count);
  if (ways.length === 1 && ways[0].result === 'answered') return `${asked}, all answered`;
  const words = { answered: 'answered', moved: 'moved', missing: 'not found', failed: 'failed' };
  return `${asked}: ${ways.map((way) => `${way.count} ${words[way.result]}`).join(', ')}`;
}
