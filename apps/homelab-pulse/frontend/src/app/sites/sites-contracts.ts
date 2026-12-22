/**
 * What the receiver answers about the sites the lab hosts. A stranger gets the public sites only,
 * and of a site whose detail is `status` only whether it works and how fast: everything else of it
 * is null. What the browser is not told is in no answer, so nothing here is hidden by the page.
 */
export type SiteState = 'up' | 'down' | 'unknown';
export type SiteCause = 'edge' | 'path' | 'app' | 'certificate';
export type SiteIcon =
  'globe' | 'inbox' | 'pulse' | 'food' | 'sliders' | 'archive' | 'code' | 'logs' | 'key' | 'queue';
export type SiteWindow = '1h' | '24h' | '7d' | '30d';
export const siteWindows: readonly SiteWindow[] = ['1h', '24h', '7d', '30d'];
/** How the site answered a visitor: 1xx and 2xx, 3xx, 4xx (not found or refused), 5xx. */
export type SiteResult = 'answered' | 'moved' | 'missing' | 'failed';
export const siteResults: readonly SiteResult[] = ['answered', 'moved', 'missing', 'failed'];
/** Who asked: a person's browser, a program, or a device of the lab's own networks. */
export type SiteVisitor = 'person' | 'bot' | 'own';

/** One request through the edge, as a visitor's goes, in milliseconds; the four parts add up to it. */
export interface SiteCheckParts {
  connect: number;
  encrypt: number;
  wait: number;
  download: number;
  /** Finding the address; a browser remembers it, so it is not in the sum. Null: not measured. */
  lookup: number | null;
}

export interface SiteCheck {
  at: string;
  /** Null: the site did not answer as it should. */
  milliseconds: number | null;
  parts: SiteCheckParts | null;
  /** The same page asked straight from the app, past the edge. Null: no answer, or not published. */
  directMilliseconds: number | null;
}

/** The checks of the last quarter of an hour, oldest first: seconds before `at`, and the answer time. */
export interface SiteRecent {
  at: string;
  secondsBefore: number[];
  milliseconds: (number | null)[];
}

export interface SiteVersion {
  name: string;
  installedAt: string | null;
}

export type SiteRequestCounts = Record<SiteResult, number>;

/** One request of a visitor, as the edge answered it. The count keeps no address or link of it. */
export interface SiteRequest {
  at: string;
  result: SiteResult;
  /** How long the edge took to answer; null: not timed. */
  milliseconds: number | null;
  from: SiteVisitor;
  /** Whether it began a visit: the first request of one visitor after half an hour without any. */
  visit: boolean;
  /** The country the address is registered to: on every visitor's request, but not on the lab's own. */
  country: string | null;
}

export interface SiteTraffic {
  /** The requests of the last hour, by how they were answered. */
  lastHour: SiteRequestCounts;
  /** The visits of the last 24 hours, by who made them. */
  lastDay: { people: number; bots: number; own: number };
  /** The requests of the last five minutes, oldest first, thinned out evenly where there are many. */
  recent: SiteRequest[];
}

export interface Site {
  alias: string;
  name: string;
  about: string;
  icon: SiteIcon;
  access: 'public' | 'private';
  detail: 'full' | 'status';
  url: string | null;
  /** The public alias of the machine it runs on: `gateway` is the edge itself. */
  node: string | null;
  /**
   * Down after two checks in a row without an answer, or after the first one when no good one came
   * before it; unknown when nobody has checked for 90 s.
   */
  state: SiteState;
  /** Since when: the start of the outage, or the start of the checks without an outage or a gap. */
  since: string | null;
  /** What stands in the way now; null for a site that does not publish it. */
  cause: SiteCause | null;
  lastCheck: SiteCheck | null;
  recent: SiteRecent | null;
  lastHour: { checks: number; answered: number };
  uptime: { days: number; checks: number; answered: number };
  /** The last 30 days, oldest first, in percent of the checks answered; null: no checks that day. */
  days: (number | null)[];
  certificateExpiresAt: string | null;
  memory: { usedBytes: number; limitBytes: number | null } | null;
  runningSince: string | null;
  version: SiteVersion | null;
  /** Null for a site whose visits are not counted or not published, and while the count has stopped. */
  traffic: SiteTraffic | null;
}

export interface Sites {
  schemaVersion: number;
  /** When what is shown was made: the browser keeps the newer of two. */
  publishedAt: string;
  /** When this answer was made, by the receiver's clock. */
  generatedAt: string;
  /** Whether the full view was given (asked over WireGuard). */
  owner: boolean;
  everySeconds: number;
  /** When the edge's count of the visits last came; null when it has not come for a while. */
  countedAt: string | null;
  sites: Site[];
}

export interface SiteContainer {
  name: string;
  /** A commit of our own, or the version of someone else's program (the owner only). */
  version: string | null;
  state: string;
  startedAt: string | null;
  restarts: number | null;
  memoryUsedBytes: number | null;
  memoryLimitBytes: number | null;
  /** Processor cores in use now, and the readings of the last quarter of an hour, oldest first. */
  cpuCores: number | null;
  cpuLimitCores: number | null;
  cpuLine: number[];
}

export interface SiteOutage {
  startedAt: string;
  endedAt: string | null;
  /** What broke first: the site's own `cause` may be another by now. */
  cause: SiteCause | null;
}

export interface SiteRecord {
  milliseconds: number;
  at: string;
}

/** What the visits of a site add up to; the days and hours are in UTC. */
export interface SiteVisits {
  /** The first day anything was counted; null: nothing yet. */
  countingSince: string | null;
  /** People's visits of the last 7 days by the country their address is registered to, most first. */
  countries: { country: string; people: number }[];
  /** When the first of `hours` began. */
  hoursFrom: string;
  /** People's visits in every hour of the last 28 days, oldest first; null: not counted then. */
  hours: (number | null)[];
  /** The minute with the most requests. */
  busiest: { requests: number; at: string } | null;
  /** Every country people came from, and the last day they did. */
  seen: { country: string; lastDay: string }[];
  /** The country the lab is in. */
  home: string | null;
}

/** `/api/v1/sites/{alias}.json` */
export interface SiteDetail {
  schemaVersion: number;
  generatedAt: string;
  alias: string;
  containers: SiteContainer[] | null;
  /** The last 90 days in UTC, oldest first; no checks: nobody looked that day. */
  days: { day: string; checks: number; answered: number }[];
  /** Newest first, at most ten. */
  outages: SiteOutage[];
  records: {
    countingSince: string | null;
    fastest: SiteRecord | null;
    slowest: SiteRecord | null;
    longestRun: { startedAt: string; endedAt: string | null } | null;
  };
  /** Null for a site whose visits are not counted or not published. */
  visits: SiteVisits | null;
}

/** `/api/v1/sites/{alias}/{window}.json` */
export interface SiteHistory {
  schemaVersion: number;
  generatedAt: string;
  alias: string;
  window: SiteWindow;
  bucketSeconds: number;
  /** The borders between the steps, in ms: step 0 is under the first, the last step is over the last. */
  edges: number[];
  /** Oldest first, one for each part of the window, also where nobody checked (checks: 0). */
  buckets: SiteBucket[];
}

export interface SiteBucket {
  startedAt: string;
  checks: number;
  failed: number;
  /** How many answers fell in each step. */
  steps: number[];
  median: number | null;
  /** Nine of ten answers were at least this fast. */
  p90: number | null;
  /** What visitors asked for in that time, by how it was answered; null: not counted or not published. */
  requests: SiteRequestCounts | null;
}

/** One of fail2ban's own bans: the jail it is from and the country the address is registered to. */
export interface SecurityBan {
  jail: string;
  country: string;
  at: string;
}

/** `/api/v1/security.json`, and the `SecurityUpdated` push: the same for the owner and a stranger. */
export interface SecuritySnapshot {
  /** The bans of the last 6 hours, each one only once, in no particular order. */
  recent: SecurityBan[];
  /** The country the lab is in, as the arcs' shared destination; null where it is not configured. */
  home: string | null;
}
