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
}
