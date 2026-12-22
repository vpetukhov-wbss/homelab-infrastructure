import { formatDate } from '@angular/common';
import {
  SecurityBan,
  SecuritySnapshot,
  Site,
  SiteCause,
  SiteRequest,
  SiteRequestCounts,
  Sites,
  SiteState,
  siteResults,
} from './sites-contracts';

/** What the browser holds without hearing from the receiver is no longer a live reading. */
export const HOLD_LIMIT_MS = 90_000;

function time(value: unknown): value is string {
  return typeof value === 'string' && Number.isFinite(Date.parse(value));
}

function counted(value: unknown): value is { checks: number; answered: number } {
  const item = value as { checks: number; answered: number } | null | undefined;
  return (
    Number.isSafeInteger(item?.checks) &&
    Number.isSafeInteger(item?.answered) &&
    item!.answered >= 0 &&
    item!.answered <= item!.checks
  );
}

function validRecent(recent: Site['recent']): boolean {
  return (
    recent === null ||
    (time(recent?.at) &&
      Array.isArray(recent.secondsBefore) &&
      Array.isArray(recent.milliseconds) &&
      recent.secondsBefore.length === recent.milliseconds.length)
  );
}

function amount(value: unknown): value is number {
  return Number.isSafeInteger(value) && (value as number) >= 0;
}

/** How many requests were answered in each way. */
export function validCounts(value: unknown): value is SiteRequestCounts {
  const counts = value as SiteRequestCounts | null;
  return (
    typeof counts === 'object' &&
    counts !== null &&
    siteResults.every((result) => amount(counts[result]))
  );
}

function validRequest(value: unknown): value is SiteRequest {
  const request = value as SiteRequest | null;
  return (
    typeof request === 'object' &&
    request !== null &&
    time(request.at) &&
    siteResults.includes(request.result) &&
    (request.from === 'person' || request.from === 'bot' || request.from === 'own') &&
    typeof request.visit === 'boolean' &&
    (request.milliseconds === null ||
      (Number.isFinite(request.milliseconds) && request.milliseconds >= 0)) &&
    (request.country === null || typeof request.country === 'string')
  );
}

/** No traffic is a site without it: so is one of an answer made before the visits were counted. */
function validTraffic(traffic: Site['traffic'] | undefined): boolean {
  if (traffic == null) return true;
  const day = traffic.lastDay;
  return (
    validCounts(traffic.lastHour) &&
    typeof day === 'object' &&
    day !== null &&
    amount(day.people) &&
    amount(day.bots) &&
    amount(day.own) &&
    Array.isArray(traffic.recent) &&
    traffic.recent.every(validRequest)
  );
}

function validSite(value: unknown): value is Site {
  const site = value as Site | null;
  return (
    typeof site === 'object' &&
    site !== null &&
    typeof site.alias === 'string' &&
    site.alias !== '' &&
    typeof site.name === 'string' &&
    (site.access === 'public' || site.access === 'private') &&
    (site.state === 'up' || site.state === 'down' || site.state === 'unknown') &&
    validRecent(site.recent) &&
    counted(site.lastHour) &&
    counted(site.uptime) &&
    Array.isArray(site.days) &&
    validTraffic(site.traffic)
  );
}

/** A snapshot this page knows how to read. */
export function validSites(value: unknown): value is Sites {
  const snapshot = value as Sites | null;
  return (
    typeof snapshot === 'object' &&
    snapshot !== null &&
    snapshot.schemaVersion === 1 &&
    time(snapshot.publishedAt) &&
    time(snapshot.generatedAt) &&
    typeof snapshot.owner === 'boolean' &&
    (snapshot.countedAt == null || time(snapshot.countedAt)) &&
    Array.isArray(snapshot.sites) &&
    snapshot.sites.every(validSite)
  );
}

/**
 * The newer of two snapshots, by when the receiver made what they show (`publishedAt`): an answer
 * made before a push never replaces the push. Of two with the same content the later `generatedAt`
 * wins, since it is the better anchor for the clock.
 */
export function newerSites(current: Sites | undefined, next: Sites): Sites | undefined {
  if (!validSites(next)) return current;
  if (!current) return next;
  const made = Date.parse(next.publishedAt) - Date.parse(current.publishedAt);
  if (made !== 0) return made > 0 ? next : current;
  return Date.parse(next.generatedAt) >= Date.parse(current.generatedAt) ? next : current;
}

function validBan(value: unknown): value is SecurityBan {
  const ban = value as SecurityBan | null;
  return (
    typeof ban === 'object' &&
    ban !== null &&
    typeof ban.jail === 'string' &&
    typeof ban.country === 'string' &&
    time(ban.at)
  );
}

/** A security snapshot this page knows how to read. */
export function validSecurity(value: unknown): value is SecuritySnapshot {
  const snapshot = value as SecuritySnapshot | null;
  return (
    typeof snapshot === 'object' &&
    snapshot !== null &&
    Array.isArray(snapshot.recent) &&
    snapshot.recent.every(validBan) &&
    (snapshot.home === null || typeof snapshot.home === 'string')
  );
}

/**
 * The sites as they are now: once nothing has been heard for a while, nobody knows whether they work
 * or who is asking for them.
 */
export function sitesNow(sites: readonly Site[], stale: boolean): readonly Site[] {
  return stale
    ? sites.map((site) => ({
        ...site,
        state: 'unknown' as const,
        since: null,
        cause: null,
        traffic: null,
      }))
    : sites;
}

/** The word that goes with the colour of a state. */
export const stateWord: Record<SiteState, string> = {
  up: 'up',
  down: 'down',
  unknown: 'not checked lately',
};

export type Tone = 'good' | 'bad' | 'quiet';

/** "11 of 11 up", or in words how many are not: the number up never stands alone when some are down. */
export function fleetChip(sites: readonly Site[]): { text: string; tone: Tone } | null {
  if (!sites.length) return null;
  const count = (state: SiteState) => sites.filter((site) => site.state === state).length;
  const down = count('down');
  const unknown = count('unknown');
  if (unknown === sites.length) return { text: 'No site was checked lately', tone: 'quiet' };
  const parts = [`${count('up')} of ${sites.length} up`];
  if (down) parts.push(`${down} down`);
  if (unknown) parts.push(`${unknown} not checked lately`);
  return { text: parts.join(', '), tone: down ? 'bad' : unknown ? 'quiet' : 'good' };
}

/** "21 Dec, 14:05", in the reader's own time. */
export function moment(at: string | null | undefined): string {
  return time(at) ? formatDate(at, 'd MMM, HH:mm', 'en-US') : '—';
}

/** "21 Dec", for a day the receiver counts in UTC. */
export function utcDay(day: string): string {
  // As a text it would be read as midnight in the reader's zone, which can be the day before in UTC.
  return time(day) ? formatDate(Date.parse(day), 'd MMM', 'en-US', 'UTC') : '—';
}

/** The state of a site in a sentence that claims only what the checks have seen. */
export function stateText(site: Site): { text: string; tone: Tone } {
  if (site.state === 'up') {
    return {
      text: site.since ? `No outage seen since ${moment(site.since)}` : 'Up',
      tone: 'good',
    };
  }
  if (site.state === 'down') {
    return { text: site.since ? `Down since ${moment(site.since)}` : 'Down', tone: 'bad' };
  }
  return { text: site.lastCheck ? 'Not checked for a while' : 'Not checked yet', tone: 'quiet' };
}

/**
 * What stood in the way, in a few words; a site that publishes no cause gets none. An answer that
 * is not the expected one counts as a failure too, so these do not say that there was silence.
 */
export function causeText(cause: SiteCause | null): string {
  return cause
    ? {
        edge: 'The edge server did not answer',
        path: 'The edge could not reach the app',
        app: 'The app did not answer as it should',
        certificate: 'The certificate was not valid',
      }[cause]
    : 'The site did not answer as it should';
}

/**
 * How many of the sites that are down still answer when asked past the edge, when the edge server
 * is all that is known to be broken; null when that is not the whole story.
 */
export function edgeOutage(sites: readonly Site[]): { sites: number; answering: number } | null {
  const down = sites.filter((site) => site.state === 'down');
  const causes = down.map((site) => site.cause).filter((cause) => cause !== null);
  if (down.length < 2 || !causes.length || causes.some((cause) => cause !== 'edge')) return null;
  return {
    sites: down.length,
    answering: down.filter((site) => site.lastCheck?.directMilliseconds != null).length,
  };
}

/** "45 ms", "1,240 ms", "12.4 s": an answer faster than a millisecond is "<1 ms", never 0. */
export function milliseconds(value: number | null | undefined): string {
  if (value == null || !Number.isFinite(value) || value < 0) return '—';
  if (value < 1) return '<1 ms';
  if (value < 9.95) return `${Number(value.toFixed(1))} ms`;
  if (value < 9999.5) return `${Math.round(value).toLocaleString('en-US')} ms`;
  return `${(value / 1000).toFixed(1)} s`;
}

/** "45 s", "12 min", "5 h 12 min", "1 day 4 h", "13 days": how long something has lasted. */
export function formatSpan(seconds: number | null | undefined): string {
  if (seconds == null || !Number.isFinite(seconds) || seconds < 0) return '—';
  if (seconds < 60) return `${Math.floor(seconds)} s`;
  const minutes = Math.floor(seconds / 60);
  if (minutes < 60) return `${minutes} min`;
  const hours = Math.floor(minutes / 60);
  if (hours < 24) return minutes % 60 ? `${hours} h ${minutes % 60} min` : `${hours} h`;
  const days = Math.floor(hours / 24);
  const name = `${days} ${days === 1 ? 'day' : 'days'}`;
  return days < 7 && hours % 24 ? `${name} ${hours % 24} h` : name;
}

/** "8 s ago", "3 min ago". */
export function formatAgo(seconds: number | null): string {
  return seconds == null ? '—' : `${formatSpan(seconds)} ago`;
}

/**
 * How many of the checks were answered, in percent; null when there were none. One failed check
 * is enough for it not to say 100, and one answered for it not to say 0.
 */
export function uptimeText(counts: { checks: number; answered: number }): string | null {
  if (counts.checks <= 0) return null;
  if (counts.answered >= counts.checks) return '100%';
  if (counts.answered <= 0) return '0%';
  const percent = Math.floor((10_000 * counts.answered) / counts.checks) / 100;
  return `${Math.max(0.01, percent).toFixed(2)}%`;
}

export type DayState = 'none' | 'full' | 'part' | 'down';

/** A day nobody looked at is its own state: it is neither good nor bad. */
export function dayState(percent: number | null | undefined): DayState {
  if (percent == null) return 'none';
  if (percent >= 100) return 'full';
  return percent > 0 ? 'part' : 'down';
}

/** The first day with checks when the strip does not reach back to its start; null when it does. */
export function firstDay(days: readonly (number | null)[], generatedAt: string): string | null {
  const first = days.findIndex((day) => day !== null);
  if (first <= 0 || !time(generatedAt)) return null;
  const day = new Date(generatedAt);
  day.setUTCDate(day.getUTCDate() - (days.length - 1 - first));
  return day.toISOString().slice(0, 10);
}

/** What the line under a strip of days says of its length, and of the part with checks. */
export function uptimeSpan(site: Site, generatedAt: string): string {
  const since = firstDay(site.days, generatedAt);
  return since ? `Counting since ${utcDay(since)}` : `Last ${site.days.length} days`;
}

/** Whole days until the certificate ends, by the receiver's clock; negative once it has. */
export function certificateDays(
  expiresAt: string | null,
  generatedAt: string,
  heldMilliseconds: number,
): number | null {
  if (!time(expiresAt) || !time(generatedAt)) return null;
  const left = Date.parse(expiresAt) - Date.parse(generatedAt) - Math.max(0, heldMilliseconds);
  return Math.floor(left / 86_400_000);
}

/** "61 days", "1 day", "under a day", "expired". */
export function certificateText(days: number | null): string {
  if (days == null) return '—';
  if (days < 0) return 'Expired';
  if (days === 0) return 'Under a day';
  return `${days} ${days === 1 ? 'day' : 'days'}`;
}
