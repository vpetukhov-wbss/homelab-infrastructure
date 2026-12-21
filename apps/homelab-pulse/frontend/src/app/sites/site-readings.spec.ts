import { describe, expect, it } from 'vitest';
import { corePercent, memoryUse } from './containers-panel';
import { dueAgain, historyKeeps, validDetail, validHistory } from './site-readings';
import { SiteDetail, SiteHistory } from './sites-contracts';

const detail: SiteDetail = {
  schemaVersion: 1,
  generatedAt: '2026-12-21T12:00:00Z',
  alias: 'first',
  containers: null,
  days: [],
  outages: [],
  records: { countingSince: null, fastest: null, slowest: null, longestRun: null },
};

const history: SiteHistory = {
  schemaVersion: 1,
  generatedAt: '2026-12-21T12:00:00Z',
  alias: 'first',
  window: '1h',
  bucketSeconds: 60,
  edges: [5, 10],
  buckets: [
    {
      startedAt: '2026-12-21T11:00:00Z',
      checks: 0,
      failed: 0,
      steps: [0, 0, 0],
      median: null,
      p90: null,
    },
  ],
};

describe('When a reading of a site is asked for again', () => {
  const asked = { url: '/first.json', check: 'one', at: 1000 };

  it('is at every new check for what follows the checks', () => {
    expect(dueAgain(asked, 'two', 1200, historyKeeps['1h'], false)).toBe(true);
    expect(dueAgain(asked, 'one', 999_999, historyKeeps['1h'], false)).toBe(false);
  });

  it('is about once a minute for a day, and once in five for a week or a month', () => {
    const after = (window: '24h' | '7d' | '30d', seconds: number) =>
      dueAgain(asked, 'two', asked.at + seconds * 1000, historyKeeps[window], false);
    expect([after('24h', 45), after('24h', 60)]).toEqual([false, true]);
    expect([after('7d', 285), after('7d', 300)]).toEqual([false, true]);
    expect([after('30d', 285), after('30d', 300)]).toEqual([false, true]);
  });

  it('is with the next snapshot when it could not be read', () => {
    expect(dueAgain(asked, 'one', 1001, historyKeeps['30d'], true)).toBe(true);
  });
});

describe('An answer about one site', () => {
  it('is taken only for the site and the window that were asked about', () => {
    expect(validDetail(detail, 'first')).toBe(true);
    expect(validDetail(detail, 'second')).toBe(false);
    expect(validHistory(history, 'first', '1h')).toBe(true);
    expect(validHistory(history, 'second', '1h')).toBe(false);
    expect(validHistory(history, 'first', '24h')).toBe(false);
  });

  it('is refused in a shape the page cannot draw', () => {
    expect(validDetail({ ...detail, schemaVersion: 2 }, 'first')).toBe(false);
    expect(validDetail({ ...detail, days: null as unknown as [] }, 'first')).toBe(false);
    expect(
      validDetail({ ...detail, records: null as unknown as SiteDetail['records'] }, 'first'),
    ).toBe(false);
    expect(validHistory({ ...history, edges: [10, 5] }, 'first', '1h')).toBe(false);
    expect(validHistory({ ...history, edges: [5] }, 'first', '1h')).toBe(false);
    const short = [{ ...history.buckets[0], steps: [0, 0] }];
    expect(validHistory({ ...history, buckets: short }, 'first', '1h')).toBe(false);
  });
});

describe('What a container uses', () => {
  it('is a share of one core, and never nothing when it is a little', () => {
    expect(corePercent(0)).toBe('0%');
    expect(corePercent(0.0004)).toBe('<0.1%');
    expect(corePercent(0.032)).toBe('3.2%');
    expect(corePercent(1.246)).toBe('125%');
    expect(corePercent(null)).toBeNull();
  });

  it('is measured against a limit only where there is one', () => {
    const MiB = 1024 ** 2;
    expect(memoryUse(96 * MiB, 384 * MiB)).toEqual({ text: '96 MiB of 384 MiB', percent: 25 });
    expect(memoryUse(400 * MiB, 384 * MiB)?.percent).toBe(100);
    expect(memoryUse(96 * MiB, null)).toEqual({ text: '96 MiB, no limit', percent: null });
    expect(memoryUse(null, 384 * MiB)).toBeNull();
  });
});
