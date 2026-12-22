import { afterEach, describe, expect, it, vi } from 'vitest';
import { SiteBucket, SiteHistory, SiteRequestCounts } from './sites-contracts';
import {
  arcPath,
  countedSpan,
  farthest,
  requestBars,
  resultsText,
  scaleTop,
  visitorText,
  visitorsText,
  weekHours,
  worldMarks,
} from './visits';

afterEach(() => vi.unstubAllEnvs());

function bucket(minute: number, requests: SiteRequestCounts | null): SiteBucket {
  const startedAt = new Date(Date.parse('2026-12-21T11:58:00Z') + minute * 60_000).toISOString();
  return { startedAt, checks: 4, failed: 0, steps: [0, 4, 0], median: 9, p90: 9, requests };
}

function history(...buckets: SiteBucket[]): SiteHistory {
  return {
    schemaVersion: 1,
    generatedAt: '2026-12-21T12:00:30Z',
    alias: 'first',
    window: '1h',
    bucketSeconds: 60,
    edges: [5, 10],
    buckets,
  };
}

const some = { answered: 3, moved: 0, missing: 1, failed: 0 };

describe('The requests of a window', () => {
  it('stand as bars, the answered at the bottom, on a round scale', () => {
    const bars = requestBars(history(bucket(0, null), bucket(1, some), bucket(2, null)))!;
    expect(bars.top).toBe(4);
    expect(bars.columns).toBe(3);
    const path = Object.fromEntries(bars.parts.map((part) => [part.result, part.path]));
    expect(path).toEqual({
      answered: 'M11 25h8V100h-8z',
      moved: '',
      missing: 'M11 0h8V25h-8z',
      failed: '',
    });
  });

  it('mark where nothing was counted, but not the part that still goes on', () => {
    const bars = requestBars(history(bucket(0, null), bucket(1, some), bucket(2, null)))!;
    expect(bars.uncounted).toEqual([{ left: 0, width: 100 / 3 }]);
    expect(requestBars(history(bucket(0, null), bucket(1, null)))).toBeNull();
  });

  it('keep a single request in sight beside many', () => {
    const many = { answered: 390, moved: 0, missing: 0, failed: 1 };
    const bars = requestBars(history(bucket(0, many)))!;
    expect(bars.top).toBe(400);
    expect(bars.parts.find((part) => part.result === 'failed')?.path).toBe('M1 1.3h8V2.5h-8z');
  });

  it('have a scale that ends on a round number', () => {
    expect([0, 4, 5, 7, 11, 25, 31, 41, 61, 101, 2500].map(scaleTop)).toEqual([
      4, 4, 6, 10, 20, 30, 40, 60, 100, 200, 3000,
    ]);
  });

  it('are said in words, leaving out the ways that did not happen', () => {
    expect(resultsText({ answered: 1200, moved: 0, missing: 3, failed: 1 })).toBe(
      '1,200 answered, 3 not found, 1 failed',
    );
    expect(resultsText({ answered: 0, moved: 0, missing: 0, failed: 0 })).toBe('none');
  });
});

describe('The visitors', () => {
  it('are told apart, and the lab’s own are the reader’s only when the reader is the owner', () => {
    expect(visitorsText({ people: 12, bots: 30, own: 2 }, true)).toBe(
      '12 people, 30 bots, 2 from your devices',
    );
    expect(visitorsText({ people: 1, bots: 1, own: 0 }, false)).toBe('1 person, 1 bot');
    expect(visitorsText({ people: 0, bots: 0, own: 3 }, false)).toBe('3 from the lab itself');
    expect(visitorsText({ people: 0, bots: 0, own: 0 }, true)).toBe('nobody yet');
    expect(visitorText({ from: 'person', visit: true }, false)).toBe('A person, new visit');
    expect(visitorText({ from: 'own', visit: false }, true)).toBe('One of your devices');
    expect(visitorText({ from: 'own', visit: false }, false)).toBe('The lab itself');
  });

  it('come by the hour of the reader’s own week, and an hour not counted is not a quiet one', () => {
    vi.stubEnv('TZ', 'Europe/Sofia');
    // Monday 10:00 UTC is noon in Sofia.
    const week = weekHours({ hoursFrom: '2026-12-21T10:00:00Z', hours: [1, null, 2, 0] });
    expect(week[0][12]).toEqual({ visits: 1, weeks: 1 });
    expect(week[0][13]).toEqual({ visits: null, weeks: 0 });
    expect(week[0][14]).toEqual({ visits: 2, weeks: 1 });
    expect(week[0][15]).toEqual({ visits: 0, weeks: 1 });
    // Sunday 23:00 UTC is already Monday there, and a week later the same hour adds up.
    const hours = Array.from({ length: 169 }, (_, index) => (index % 168 === 0 ? 3 : null));
    const late = weekHours({ hoursFrom: '2026-12-13T23:00:00Z', hours });
    expect(late[0][1]).toEqual({ visits: 6, weeks: 2 });
    expect(late[6][23]).toEqual({ visits: null, weeks: 0 });
  });

  it('are counted for a span only from the day the count began', () => {
    const at = '2026-12-21T12:00:00Z';
    expect(countedSpan('2026-12-20', at, 7)).toBe('Since 20 Dec');
    expect(countedSpan('2026-12-16', at, 7)).toBe('Since 16 Dec');
    expect(countedSpan('2026-12-15', at, 7)).toBe('Last 7 days');
    expect(countedSpan(null, at, 7)).toBe('Last 7 days');
    expect(countedSpan('2026-11-24', at, 28, 'Last 4 weeks')).toBe('Last 4 weeks');
    expect(countedSpan('2026-11-25', at, 28, 'Last 4 weeks')).toBe('Since 25 Nov');
  });
});

describe('The countries', () => {
  it('stand where their names go, as large as their share of the visits', () => {
    const marks = worldMarks([
      { country: 'BG', people: 8 },
      { country: 'ZZ', people: 2 },
      { country: 'DE', people: 2 },
    ]);
    const round = (value: number) => Math.round(value * 100) / 100;
    expect(marks.map((mark) => [mark.name, ...[mark.x, mark.y, mark.radius].map(round)])).toEqual([
      ['Bulgaria', 205.2, 32.5, 6.8],
      ['Germany', 189.7, 24, 4.3],
    ]);
  });

  it('send an arc to the lab, but not from the lab itself or from nowhere', () => {
    expect(arcPath('DE', 'BG')).toMatch(/^M189\.7 24Q197\.45\d* 18\.3 205\.2 32\.5$/);
    expect(arcPath('BG', 'BG')).toBeNull();
    expect(arcPath('ZZ', 'BG')).toBeNull();
  });

  it('give the farthest one people came from', () => {
    const seen = [
      { country: 'BG', lastDay: '2026-12-21' },
      { country: 'US', lastDay: '2026-12-18' },
      { country: 'ZZ', lastDay: '2026-12-21' },
      { country: 'DE', lastDay: '2026-12-20' },
    ];
    expect(farthest({ seen, home: 'BG' })).toEqual({
      country: 'US',
      km: expect.closeTo(9225.9, 0),
      lastDay: '2026-12-18',
    });
    expect(farthest({ seen: seen.slice(0, 1), home: 'BG' })).toBeNull();
    expect(farthest({ seen, home: null })).toBeNull();
  });
});
