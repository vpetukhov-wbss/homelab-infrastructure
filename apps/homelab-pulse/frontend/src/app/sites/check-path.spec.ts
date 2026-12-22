import { describe, expect, it } from 'vitest';
import { beadDuration, beadOffsets, checkSplit, pathStops } from './check-path';
import { Site, SiteCause } from './sites-contracts';

function site(extra: Partial<Site> = {}): Site {
  return {
    alias: 'first',
    name: 'First site',
    about: 'A sample',
    icon: 'inbox',
    access: 'public',
    detail: 'full',
    url: null,
    node: 'data-1',
    state: 'up',
    since: null,
    cause: null,
    lastCheck: null,
    recent: null,
    lastHour: { checks: 0, answered: 0 },
    uptime: { days: 30, checks: 0, answered: 0 },
    days: [],
    certificateExpiresAt: null,
    memory: null,
    runningSince: null,
    version: null,
    traffic: null,
    ...extra,
  };
}

const keys = (of: Site) => pathStops(of).map((stop) => stop.key);
/** Where the check stopped and what lies behind it. */
const ends = (of: Site) => ({
  broken: pathStops(of).flatMap((stop) => (stop.broken ? [stop.key] : [])),
  beyond: pathStops(of).flatMap((stop) => (stop.beyond ? [stop.key] : [])),
});

describe('The path of one check', () => {
  it('starts inside the home and goes through the edge and the tunnel to the machine', () => {
    const stops = pathStops(site());
    expect(stops.map((stop) => stop.key)).toEqual(['check', 'edge', 'tunnel', 'host', 'app']);
    expect(stops[0].note).toBe('from inside the home');
    expect(stops[3].title).toBe('data-1');
    expect(stops[4]).toMatchObject({ title: 'First site', icon: 'inbox' });
  });

  it('needs no tunnel to a site on the edge’s own machine', () => {
    expect(keys(site({ node: 'gateway' }))).toEqual(['check', 'edge', 'host', 'app']);
    expect(pathStops(site({ node: 'gateway' }))[2].note).toBe('the edge’s own machine');
  });

  it('names no machine that the reader is not told', () => {
    const stops = pathStops(site({ node: null }));
    expect(stops.map((stop) => stop.key)).toEqual(['check', 'edge', 'tunnel', 'host', 'app']);
    expect(stops[3].title).toBe('Host');
  });

  it('marks the stop that the cause points at, and what lies behind it', () => {
    const down = (cause: SiteCause, node = 'data-1') => ends(site({ state: 'down', cause, node }));
    expect(down('edge')).toEqual({ broken: ['edge'], beyond: ['tunnel', 'host', 'app'] });
    expect(down('certificate')).toEqual({ broken: ['edge'], beyond: ['tunnel', 'host', 'app'] });
    expect(down('path')).toEqual({ broken: ['tunnel'], beyond: ['host', 'app'] });
    expect(down('path', 'gateway')).toEqual({ broken: ['host'], beyond: ['app'] });
    expect(down('app')).toEqual({ broken: ['app'], beyond: [] });
  });

  it('marks none when nobody has said where it broke, or nothing is broken', () => {
    const none = { broken: [], beyond: [] };
    expect(ends(site({ state: 'down', cause: null }))).toEqual(none);
    expect(ends(site({ state: 'up', cause: 'app' }))).toEqual(none);
    expect(ends(site({ state: 'unknown' }))).toEqual(none);
  });
});

describe('Where the time of a check went', () => {
  const parts = { connect: 1, encrypt: 9, wait: 30, download: 30, lookup: 4 };

  it('lists the measured parts in the order they happen, and one of them as the largest', () => {
    const split = checkSplit(parts);
    expect(split.map((part) => part.key)).toEqual(['connect', 'encrypt', 'wait', 'download']);
    expect(split.map((part) => part.milliseconds)).toEqual([1, 9, 30, 30]);
    expect(split.filter((part) => part.largest).map((part) => part.key)).toEqual(['wait']);
  });

  it('has no parts where none were measured', () => {
    expect(checkSplit(null)).toEqual([]);
    expect(checkSplit(undefined)).toEqual([]);
  });

  it('sends the bead from the first stop to the last, never backwards', () => {
    for (const offsets of [
      beadOffsets(5, parts),
      beadOffsets(4, null),
      beadOffsets(5, { connect: 900, encrypt: 90, wait: 5, download: 5, lookup: null }),
      beadOffsets(3, { connect: 0, encrypt: 0, wait: 0, download: 0, lookup: null }),
    ]) {
      expect(offsets[0]).toBe(0);
      expect(offsets.at(-1)).toBeCloseTo(1);
      offsets.slice(1).forEach((offset, leg) => expect(offset).toBeGreaterThan(offsets[leg]));
    }
    expect(beadOffsets(5, parts)[1]).toBe(0.15); // 10 of 70 ms, but long enough to be seen
    expect(beadOffsets(2, parts)).toEqual([0, 1]);
    expect(beadOffsets(1, parts)).toEqual([0]);
  });

  it('slows a check down until the eye can follow it', () => {
    expect(beadDuration(null)).toBe(3000);
    expect(beadDuration(100)).toBe(4500);
    expect(beadDuration(5000)).toBe(7000);
  });
});
