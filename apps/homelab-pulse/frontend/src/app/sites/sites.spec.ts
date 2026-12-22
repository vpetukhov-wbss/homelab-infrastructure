import { afterEach, describe, expect, it, vi } from 'vitest';
import {
  SecurityBan,
  SecuritySnapshot,
  Site,
  SiteRequest,
  SiteTraffic,
  Sites,
} from './sites-contracts';
import {
  certificateDays,
  certificateText,
  dayState,
  edgeOutage,
  fleetChip,
  formatSpan,
  milliseconds,
  moment,
  newerSites,
  sitesNow,
  stateText,
  uptimeSpan,
  uptimeText,
  utcDay,
  validSecurity,
  validSites,
} from './sites';

const now = '2026-12-21T12:00:00+00:00';

function site(extra: Partial<Site> = {}): Site {
  return {
    alias: 'first',
    name: 'First site',
    about: 'A sample',
    icon: 'globe',
    access: 'public',
    detail: 'full',
    url: 'https://first.example.test/',
    node: 'controller',
    state: 'up',
    since: '2026-12-20T08:00:00+00:00',
    cause: null,
    lastCheck: {
      at: '2026-12-21T11:59:50+00:00',
      milliseconds: 45,
      parts: null,
      directMilliseconds: 12,
    },
    recent: {
      at: '2026-12-21T11:59:50+00:00',
      secondsBefore: [15, 0],
      milliseconds: [null, 45],
    },
    lastHour: { checks: 240, answered: 239 },
    uptime: { days: 30, checks: 172_800, answered: 172_799 },
    days: Array.from({ length: 30 }, () => 100),
    certificateExpiresAt: '2027-02-20T12:00:00+00:00',
    memory: { usedBytes: 100, limitBytes: 200 },
    runningSince: '2026-12-19T12:00:00+00:00',
    version: { name: 'abc1234', installedAt: null },
    traffic: null,
    ...extra,
  };
}

const request: SiteRequest = {
  at: '2026-12-21T11:59:58.125Z',
  result: 'missing',
  milliseconds: 3,
  from: 'person',
  visit: true,
  country: 'BG',
};
const traffic: SiteTraffic = {
  lastHour: { answered: 10, moved: 1, missing: 2, failed: 0 },
  lastDay: { people: 3, bots: 4, own: 1 },
  recent: [request],
};

function snapshot(publishedAt = now, generatedAt = publishedAt, sites = [site()]): Sites {
  return {
    schemaVersion: 1,
    publishedAt,
    generatedAt,
    owner: true,
    everySeconds: 15,
    countedAt: null,
    sites,
  };
}

afterEach(() => vi.unstubAllEnvs());

describe('A snapshot of the sites', () => {
  it('keeps what the receiver made later, whichever arrives last', () => {
    const push = snapshot('2026-12-21T12:00:10Z');
    expect(newerSites(push, snapshot('2026-12-21T12:00:05Z'))).toBe(push);
    // Asked before the push and answered after it: stamped later, but made of the state before.
    expect(newerSites(push, snapshot('2026-12-21T12:00:05Z', '2026-12-21T12:00:11Z'))).toBe(push);
    const later = snapshot('2026-12-21T12:00:25Z');
    expect(newerSites(push, later)).toBe(later);
    expect(newerSites(undefined, push)).toBe(push);
  });

  it('takes the later answer with the same content, for its clock', () => {
    const push = snapshot('2026-12-21T12:00:10Z');
    const answer = snapshot('2026-12-21T12:00:10Z', '2026-12-21T12:00:17Z');
    expect(newerSites(push, answer)).toBe(answer);
    expect(newerSites(answer, push)).toBe(answer);
  });

  it('refuses what it cannot read', () => {
    const current = snapshot();
    const broken: unknown[] = [
      null,
      'sites',
      { ...current, schemaVersion: 2 },
      { ...current, publishedAt: 'whenever' },
      { ...current, generatedAt: undefined },
      { ...current, owner: undefined },
      { ...current, sites: null },
      { ...current, sites: [null] },
      { ...current, sites: [site({ alias: '' })] },
      { ...current, sites: [site({ state: 'fine' as 'up' })] },
      { ...current, sites: [site({ access: 'secret' as 'private' })] },
      { ...current, sites: [site({ lastHour: { checks: 1, answered: 2 } })] },
      { ...current, sites: [site({ days: null as unknown as [] })] },
      { ...current, sites: [site({ recent: { at: now, secondsBefore: [0], milliseconds: [] } })] },
      { ...current, countedAt: 'whenever' },
      {
        ...current,
        sites: [site({ traffic: { ...traffic, lastHour: { answered: 1 } } as never })],
      },
      {
        ...current,
        sites: [site({ traffic: { ...traffic, lastDay: { people: -1, bots: 0, own: 0 } } })],
      },
      { ...current, sites: [site({ traffic: { ...traffic, recent: null as never } })] },
      ...[
        { result: 'lost' },
        { from: 'someone' },
        { at: 'now' },
        { visit: 'yes' },
        { milliseconds: -1 },
      ].map((change) => ({
        ...current,
        sites: [site({ traffic: { ...traffic, recent: [{ ...request, ...change } as never] } })],
      })),
    ];
    for (const next of broken) {
      expect(validSites(next)).toBe(false);
      expect(newerSites(current, next as Sites)).toBe(current);
    }
    expect(validSites(current)).toBe(true);
    expect(validSites(snapshot(now, now, [site({ lastCheck: null, recent: null })]))).toBe(true);
    expect(validSites({ ...snapshot(now, now, [site({ traffic })]), countedAt: now })).toBe(true);
    // An answer made before the visits were counted has none.
    const older = structuredClone(snapshot()) as unknown as {
      countedAt?: string;
      sites: { traffic?: unknown }[];
    };
    delete older.countedAt;
    delete older.sites[0].traffic;
    expect(validSites(older)).toBe(true);
  });
});

describe('A snapshot of security', () => {
  const ban: SecurityBan = { jail: 'sshd', country: 'US', at: now };
  const current: SecuritySnapshot = { recent: [ban], home: 'BG' };

  it('refuses what it cannot read', () => {
    const broken: unknown[] = [
      null,
      'security',
      { ...current, recent: null },
      { ...current, recent: [null] },
      { ...current, recent: [{ ...ban, jail: undefined }] },
      { ...current, recent: [{ ...ban, country: undefined }] },
      { ...current, recent: [{ ...ban, at: 'whenever' }] },
      { ...current, home: 1 },
    ];
    for (const next of broken) {
      expect(validSecurity(next)).toBe(false);
    }
    expect(validSecurity(current)).toBe(true);
    expect(validSecurity({ ...current, recent: [] })).toBe(true);
    expect(validSecurity({ ...current, home: null })).toBe(true);
  });
});

describe('The state of the sites', () => {
  const up = site();
  const down = site({ state: 'down', cause: 'app' });
  const unknown = site({ state: 'unknown', since: null });

  it('counts those that are up and never leaves out those that are not', () => {
    expect(fleetChip([up, up, up])).toEqual({ text: '3 of 3 up', tone: 'good' });
    expect(fleetChip([up, down, up])).toEqual({ text: '2 of 3 up, 1 down', tone: 'bad' });
    expect(fleetChip([down, down])).toEqual({ text: '0 of 2 up, 2 down', tone: 'bad' });
    expect(fleetChip([up, unknown])).toEqual({
      text: '1 of 2 up, 1 not checked lately',
      tone: 'quiet',
    });
    expect(fleetChip([up, down, unknown])?.text).toBe('1 of 3 up, 1 down, 1 not checked lately');
    expect(fleetChip([unknown, unknown])).toEqual({
      text: 'No site was checked lately',
      tone: 'quiet',
    });
    expect(fleetChip([])).toBeNull();
  });

  it('claims no more than the checks have seen', () => {
    vi.stubEnv('TZ', 'Europe/Sofia');
    expect(stateText(up)).toEqual({ text: 'No outage seen since 20 Dec, 10:00', tone: 'good' });
    expect(stateText(site({ since: null })).text).toBe('Up');
    expect(stateText({ ...down, since: '2026-12-21T11:34:00Z' })).toEqual({
      text: 'Down since 21 Dec, 13:34',
      tone: 'bad',
    });
    expect(stateText(unknown).text).toBe('Not checked for a while');
    expect(stateText({ ...unknown, lastCheck: null }).text).toBe('Not checked yet');
  });

  it('knows of no site how it is or who asks for it once nothing has been heard for long', () => {
    expect(sitesNow([up, down], false)).toEqual([up, down]);
    expect(sitesNow([up, down], true)).toEqual([
      { ...up, state: 'unknown', since: null },
      { ...down, state: 'unknown', since: null, cause: null },
    ]);
    expect(sitesNow([site({ traffic })], false)[0].traffic).toBe(traffic);
    expect(sitesNow([site({ traffic })], true)[0].traffic).toBeNull();
  });

  it('blames the edge server only when nothing else is known to be broken', () => {
    const edge = site({ state: 'down', cause: 'edge' });
    const silent = site({
      state: 'down',
      cause: 'edge',
      lastCheck: { at: now, milliseconds: null, parts: null, directMilliseconds: null },
    });
    expect(edgeOutage([edge, edge, silent, up])).toEqual({ sites: 3, answering: 2 });
    expect(edgeOutage([edge, down])).toBeNull();
    expect(edgeOutage([edge, up])).toBeNull(); // one site alone says little about the edge
    // A stranger is not told the cause of every site.
    const untold = site({ state: 'down', cause: null });
    expect(edgeOutage([edge, untold])?.sites).toBe(2);
    expect(edgeOutage([untold, untold])).toBeNull();
  });
});

describe('Uptime', () => {
  it('does not round a failed check away', () => {
    expect(uptimeText({ checks: 5760, answered: 5760 })).toBe('100%');
    expect(uptimeText({ checks: 5760, answered: 5759 })).toBe('99.98%');
    expect(uptimeText({ checks: 172_800, answered: 172_799 })).toBe('99.99%');
    expect(uptimeText({ checks: 172_800, answered: 1 })).toBe('0.01%');
    expect(uptimeText({ checks: 40, answered: 0 })).toBe('0%');
  });

  it('has no number where nobody checked', () => {
    expect(uptimeText({ checks: 0, answered: 0 })).toBeNull();
    expect(dayState(null)).toBe('none');
  });

  it('tells a day without a failure from one with a single one', () => {
    expect(dayState(100)).toBe('full');
    expect(dayState((100 * 5759) / 5760)).toBe('part');
    expect(dayState(0.02)).toBe('part');
    expect(dayState(0)).toBe('down');
  });

  it('says from which day it counts, wherever the reader is', () => {
    const days = [...Array.from({ length: 27 }, () => null), 100, null, 99.4];
    for (const zone of ['UTC', 'Europe/Sofia', 'America/Los_Angeles']) {
      vi.stubEnv('TZ', zone);
      expect(utcDay('2026-12-19')).toBe('19 Dec');
      expect(uptimeSpan(site({ days }), now)).toBe('Counting since 19 Dec');
    }
    expect(uptimeSpan(site(), now)).toBe('Last 30 days');
    // A day without checks in the middle does not make the strip shorter.
    const paused = site({
      days: site().days.map((day, index) => (index === 12 ? null : day)),
      uptime: { ...site().uptime, days: 29 },
    });
    expect(uptimeSpan(paused, now)).toBe('Last 30 days');
  });
});

describe('The certificate', () => {
  const left = (at: string | null, held = 0) =>
    certificateText(certificateDays(at, '2026-12-21T12:00:00Z', held));

  it('counts whole days by the receiver’s clock and the time the browser has held it', () => {
    expect(left('2027-02-20T12:00:00Z')).toBe('61 days');
    expect(left('2027-02-20T12:00:00Z', 1000)).toBe('60 days');
    expect(left('2026-12-23T11:59:00Z')).toBe('1 day');
    expect(left('2026-12-22T11:59:00Z')).toBe('Under a day');
    expect(left('2026-12-21T11:59:00Z')).toBe('Expired');
  });

  it('gives nothing for a time that is not known', () => {
    expect(left(null)).toBe('—');
    expect(certificateDays('soon', now, 0)).toBeNull();
    expect(certificateDays(now, '', 0)).toBeNull();
  });
});

describe('Times in words', () => {
  it('writes an answer as exactly as it matters', () => {
    expect(milliseconds(0.4)).toBe('<1 ms');
    expect(milliseconds(4.84)).toBe('4.8 ms');
    expect(milliseconds(9.96)).toBe('10 ms');
    expect(milliseconds(1240)).toBe('1,240 ms');
    expect(milliseconds(12_400)).toBe('12.4 s');
    expect(milliseconds(null)).toBe('—');
    expect(milliseconds(-1)).toBe('—');
  });

  it('writes how long something has lasted', () => {
    expect(formatSpan(8.9)).toBe('8 s');
    expect(formatSpan(26 * 60 + 59)).toBe('26 min');
    expect(formatSpan(5 * 3600)).toBe('5 h');
    expect(formatSpan(5 * 3600 + 12 * 60)).toBe('5 h 12 min');
    expect(formatSpan(28 * 3600)).toBe('1 day 4 h');
    expect(formatSpan(13 * 86_400 + 5 * 3600)).toBe('13 days');
    expect(formatSpan(null)).toBe('—');
    expect(formatSpan(Number.NaN)).toBe('—');
  });

  it('gives a moment in the reader’s own time', () => {
    vi.stubEnv('TZ', 'Europe/Sofia');
    expect(moment('2026-12-21T22:30:00+00:00')).toBe('22 Dec, 00:30');
    expect(moment(null)).toBe('—');
    expect(moment('then')).toBe('—');
  });
});
