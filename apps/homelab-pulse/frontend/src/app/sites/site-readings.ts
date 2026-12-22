import { httpResource } from '@angular/common/http';
import { Signal, computed, effect, linkedSignal, untracked } from '@angular/core';
import { validCounts } from './sites';
import { SiteDetail, SiteHistory, SiteWindow } from './sites-contracts';

/**
 * How old the answer about a window may get, in ms. The finest follows every check; the others
 * change too little for that. Each is a little under its period (a minute, five minutes), so that
 * the check which completes the period already counts.
 */
export const historyKeeps: Record<SiteWindow, number> = {
  '1h': 0,
  '24h': 55_000,
  '7d': 295_000,
  '30d': 295_000,
};

export interface Asked {
  url: string | undefined;
  check: string | null | undefined;
  at: number;
}

/** Whether to ask again: after a failure always, otherwise when there is a new check and the answer is old enough. */
export function dueAgain(
  asked: Asked,
  check: string | null | undefined,
  now: number,
  keeps: number,
  failed: boolean,
): boolean {
  return failed || (check !== asked.check && now - asked.at >= keeps);
}

function moment(value: unknown): boolean {
  return typeof value === 'string' && Number.isFinite(Date.parse(value));
}

/** No visits are a site without them: so are those of an answer made before they were counted. */
function validVisits(visits: SiteDetail['visits'] | undefined): boolean {
  if (visits == null) return true;
  const { countries, hours, seen, busiest } = visits;
  return (
    Array.isArray(countries) &&
    countries.every(
      (item) => typeof item?.country === 'string' && Number.isSafeInteger(item.people),
    ) &&
    moment(visits.hoursFrom) &&
    Array.isArray(hours) &&
    hours.every((hour) => hour === null || Number.isSafeInteger(hour)) &&
    Array.isArray(seen) &&
    seen.every((item) => typeof item?.country === 'string' && moment(item.lastDay)) &&
    (busiest === null || (Number.isSafeInteger(busiest?.requests) && moment(busiest.at)))
  );
}

export function validDetail(detail: SiteDetail, alias: string): boolean {
  return (
    detail.schemaVersion === 1 &&
    detail.alias === alias &&
    (detail.containers === null || Array.isArray(detail.containers)) &&
    Array.isArray(detail.days) &&
    Array.isArray(detail.outages) &&
    typeof detail.records === 'object' &&
    detail.records !== null &&
    validVisits(detail.visits)
  );
}

export function validHistory(history: SiteHistory, alias: string, window: SiteWindow): boolean {
  return (
    history.schemaVersion === 1 &&
    history.alias === alias &&
    history.window === window &&
    Array.isArray(history.edges) &&
    history.edges.length > 1 &&
    history.edges.every((edge, index) => edge > (history.edges[index - 1] ?? 0)) &&
    Array.isArray(history.buckets) &&
    history.buckets.every(
      (bucket) =>
        bucket.steps?.length === history.edges.length + 1 &&
        (bucket.requests == null || validCounts(bucket.requests)),
    )
  );
}

export interface SiteReading<T> {
  /** The last good answer from this address, also while a newer one is on its way or has failed. */
  value: Signal<T | undefined>;
  /** There is nothing to show and the last look did not succeed. */
  failed: Signal<boolean>;
  retry(): void;
}

/**
 * An answer about one site. It is asked for at once when its address changes, and again with the
 * snapshots, as `dueAgain` says: one request at a time, and none while nothing is new.
 */
export function siteReading<T>(options: {
  url: () => string | undefined;
  /** When the newest check of the site was made. */
  check: () => string | null | undefined;
  /** Whatever changes with each snapshot of the sites. */
  snapshot: () => unknown;
  keeps: () => number;
  valid: (value: T) => boolean;
}): SiteReading<T> {
  const answer = httpResource<T>(() => {
    const url = options.url();
    return url ? { url, cache: 'no-store' } : undefined;
  });
  let asked: Asked = { url: undefined, check: undefined, at: 0 };
  effect(() => {
    const url = options.url();
    const check = options.check();
    options.snapshot();
    untracked(() => {
      const now = performance.now();
      if (url !== asked.url) {
        asked = { url, check, at: now }; // the resource asks by itself
        return;
      }
      const again = dueAgain(asked, check, now, options.keeps(), !!answer.error());
      if (url && again && answer.reload()) asked = { url, check, at: now };
    });
  });
  const value = linkedSignal<{ url: string | undefined; value: T | undefined }, T | undefined>({
    source: () => ({
      url: options.url(),
      value: answer.hasValue() ? answer.value() : undefined,
    }),
    computation: (now, before) => {
      if (now.value !== undefined && options.valid(now.value)) return now.value;
      return before?.source.url === now.url ? before?.value : undefined;
    },
  });
  return {
    value: value.asReadonly(),
    failed: computed(
      () =>
        value() === undefined &&
        (!!answer.error() || (answer.hasValue() && !options.valid(answer.value()))),
    ),
    retry: () => void answer.reload(),
  };
}
