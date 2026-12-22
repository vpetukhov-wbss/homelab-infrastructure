import { countryName, countryPoint, distanceKm } from './geo';
import { utcDay } from './sites';
import {
  SiteHistory,
  SiteRequest,
  SiteRequestCounts,
  SiteResult,
  SiteTraffic,
  SiteVisits,
  SiteWindow,
  siteResults,
} from './sites-contracts';

/**
 * The colour of each way a request was answered. They were chosen together, so that they stay
 * apart for those who see colours differently, on the colour of the panels.
 */
export const resultColour: Record<SiteResult, string> = {
  answered: '#00a888',
  moved: '#6f8098',
  missing: '#d28e05',
  failed: '#dc3c3d',
};

export const resultWord: Record<SiteResult, string> = {
  answered: 'Answered',
  moved: 'Moved',
  missing: 'Not found',
  failed: 'Failed',
};

export const windowWords: Record<SiteWindow, string> = {
  '1h': 'the last hour',
  '24h': 'the last 24 hours',
  '7d': 'the last 7 days',
  '30d': 'the last 30 days',
};

/** "1,234". */
export function count(value: number): string {
  return value.toLocaleString('en-US');
}

export function requestTotal(counts: SiteRequestCounts): number {
  return siteResults.reduce((sum, result) => sum + counts[result], 0);
}

/** "12 answered, 2 not found": the ways that happened, in their order. */
export function resultsText(counts: SiteRequestCounts): string {
  const parts = siteResults
    .filter((result) => counts[result] > 0)
    .map((result) => `${count(counts[result])} ${resultWord[result].toLowerCase()}`);
  return parts.length ? parts.join(', ') : 'none';
}

/** "12 people, 30 bots, 2 from your devices": who made the visits, leaving out whoever did not. */
export function visitorsText(day: SiteTraffic['lastDay'], owner: boolean): string {
  const parts = [
    day.people ? `${count(day.people)} ${day.people === 1 ? 'person' : 'people'}` : '',
    day.bots ? `${count(day.bots)} ${day.bots === 1 ? 'bot' : 'bots'}` : '',
    day.own ? `${count(day.own)} from ${owner ? 'your devices' : 'the lab itself'}` : '',
  ].filter(Boolean);
  return parts.length ? parts.join(', ') : 'nobody yet';
}

export function visitTotal(day: SiteTraffic['lastDay']): number {
  return day.people + day.bots + day.own;
}

/** Who made a request: "A person, new visit". */
export function visitorText(request: Pick<SiteRequest, 'from' | 'visit'>, owner: boolean): string {
  const who = {
    person: 'A person',
    bot: 'A bot',
    own: owner ? 'One of your devices' : 'The lab itself',
  }[request.from];
  return request.visit ? `${who}, new visit` : who;
}

/** "Last 7 days", or since when, while the count is younger than that. */
export function countedSpan(
  countingSince: string | null,
  generatedAt: string,
  days: number,
  name = `Last ${days} days`,
): string {
  const since = Date.parse(countingSince ?? '');
  const start = Date.parse(generatedAt) - (days - 1) * 86_400_000;
  // Both are whole days in UTC: the first day of the count against the first day of the span.
  return Number.isFinite(since) && since > start - (start % 86_400_000)
    ? `Since ${utcDay(countingSince!)}`
    : name;
}

/** The round number at the top of a scale, at least as large as what it has to hold. */
export function scaleTop(most: number): number {
  for (let power = 1; ; power *= 10) {
    for (const step of [4, 6, 10, 20, 30]) {
      if (step * power >= most) return step * power;
    }
  }
}

/** The bars are drawn this many units wide, and the scale is this many high; CSS stretches both. */
export const BAR = 10;
const GAP = 1;
const HEIGHT = 100;
/** A part with a request in it stays in sight, however tall the rest. */
const LEAST = 1.2;

export interface RequestBars {
  columns: number;
  top: number;
  /** For each way of answering, the outline of its part of every bar. */
  parts: { result: SiteResult; path: string }[];
  /** Parts of the window that were not counted, but for the last one while it still goes on. */
  uncounted: { left: number; width: number }[];
}

/** The requests of a window as bars, the answered at the bottom: null when none is counted. */
export function requestBars(history: SiteHistory): RequestBars | null {
  const { buckets, bucketSeconds, generatedAt } = history;
  if (!buckets.some((bucket) => bucket.requests)) return null;
  const top = scaleTop(
    Math.max(4, ...buckets.map((bucket) => (bucket.requests ? requestTotal(bucket.requests) : 0))),
  );
  const paths: Record<SiteResult, string> = { answered: '', moved: '', missing: '', failed: '' };
  const width = BAR - 2 * GAP;
  buckets.forEach((bucket, column) => {
    if (!bucket.requests) return;
    let bottom = HEIGHT;
    for (const result of siteResults) {
      const value = bucket.requests[result];
      if (!value) continue;
      const height = Math.max(LEAST, (HEIGHT * value) / top);
      const y = Math.max(0, Math.round((bottom - height) * 100) / 100);
      paths[result] +=
        `M${column * BAR + GAP} ${y}h${width}V${Math.round(bottom * 100) / 100}h-${width}z`;
      bottom = y;
    }
  });
  const over = (index: number) =>
    Date.parse(buckets[index].startedAt) + bucketSeconds * 1000 <= Date.parse(generatedAt);
  const uncounted: RequestBars['uncounted'] = [];
  buckets.forEach((bucket, index) => {
    if (bucket.requests || !over(index)) return;
    const last = uncounted.at(-1);
    const left = (100 * index) / buckets.length;
    if (last && Math.abs(last.left + last.width - left) < 1e-9) last.width += 100 / buckets.length;
    else uncounted.push({ left, width: 100 / buckets.length });
  });
  return {
    columns: buckets.length,
    top,
    parts: siteResults.map((result) => ({ result, path: paths[result] })),
    uncounted,
  };
}

/** One hour of the week in the reader's own time, over the days counted. */
export interface WeekHour {
  /** People's visits in it, over all the weeks; null: never counted. */
  visits: number | null;
  /** How many of these hours were counted. */
  weeks: number;
}

export const WEEKDAYS = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

/** People's visits by weekday and hour in the reader's time, Monday first. */
export function weekHours(visits: Pick<SiteVisits, 'hoursFrom' | 'hours'>): WeekHour[][] {
  const week = Array.from({ length: 7 }, () =>
    Array.from({ length: 24 }, (): WeekHour => ({ visits: null, weeks: 0 })),
  );
  const from = Date.parse(visits.hoursFrom);
  if (!Number.isFinite(from)) return week;
  visits.hours.forEach((value, index) => {
    if (value === null) return;
    const at = new Date(from + index * 3_600_000);
    const hour = week[(at.getDay() + 6) % 7][at.getHours()];
    hour.visits = (hour.visits ?? 0) + value;
    hour.weeks++;
  });
  return week;
}

export interface WorldMark {
  country: string;
  name: string;
  people: number;
  x: number;
  y: number;
  radius: number;
}

/** The countries with a place on the map, as circles whose area grows with the visits. */
export function worldMarks(countries: SiteVisits['countries']): WorldMark[] {
  const most = Math.max(1, ...countries.map((item) => item.people));
  return countries.flatMap((item) => {
    const point = countryPoint(item.country);
    return point
      ? [
          {
            country: item.country,
            name: countryName(item.country),
            people: item.people,
            ...point,
            radius: 1.8 + Math.sqrt(item.people / most) * 5,
          },
        ]
      : [];
  });
}

/** The way an arc takes from a country to the lab: bent up, the more the longer it is. */
export function arcPath(from: string, home: string): string | null {
  const a = countryPoint(from);
  const b = countryPoint(home);
  if (!a || !b || from === home) return null;
  const length = Math.hypot(b.x - a.x, b.y - a.y);
  const lift = Math.max(3, Math.min(a.y, b.y) - length * 0.32);
  return `M${a.x} ${a.y}Q${(a.x + b.x) / 2} ${Math.round(lift * 10) / 10} ${b.x} ${b.y}`;
}

/** The country furthest from the lab that people came from, with the last day they did. */
export function farthest(
  visits: Pick<SiteVisits, 'seen' | 'home'>,
): { country: string; km: number; lastDay: string } | null {
  if (!visits.home) return null;
  let best: { country: string; km: number; lastDay: string } | null = null;
  for (const { country, lastDay } of visits.seen) {
    const km = distanceKm(visits.home, country);
    if (km !== null && country !== visits.home && (!best || km > best.km)) {
      best = { country, km, lastDay };
    }
  }
  return best;
}
