import { describe, expect, it } from 'vitest';
import {
  LANE_MARGIN,
  dotRadius,
  dotScale,
  dotsInWindow,
  laneDots,
  laneRequests,
  laneText,
  laneX,
  nearestDot,
  requestsText,
} from './lanes';
import { SiteRecent, SiteRequest, SiteTraffic } from './sites-contracts';

const recent: SiteRecent = {
  at: '2026-12-21T11:59:50Z',
  secondsBefore: [330, 30, 15, 0],
  milliseconds: [40, 45, null, 52],
};
const dots = laneDots(recent, '2026-12-21T12:00:00Z');

describe('The lanes', () => {
  it('ages every check by the receiver’s clock', () => {
    expect(dots.map((dot) => dot.age)).toEqual([340, 40, 25, 10]);
    expect(dots.map((dot) => dot.milliseconds)).toEqual([40, 45, null, 52]);
    expect(new Date(dots[1].time).toISOString()).toBe('2026-12-21T11:59:20.000Z');
    // A checker whose clock runs ahead does not put its checks into the future.
    expect(laneDots(recent, '2026-12-21T11:59:40Z').at(-1)?.age).toBe(0);
  });

  it('has no dots without checks', () => {
    expect(laneDots(null, '2026-12-21T12:00:00Z')).toEqual([]);
    expect(laneDots(recent, '')).toEqual([]);
  });

  it('puts now near the right edge and five minutes ago on the left one', () => {
    expect(laneX(0, 510)).toBe(510 - LANE_MARGIN);
    expect(laneX(150, 510)).toBe(250);
    expect(laneX(300, 510)).toBe(0);
    expect(laneX(340, 510)).toBeLessThan(0);
  });

  it('draws a slower answer larger, within bounds, and all smaller where there is little room', () => {
    expect(dotRadius(200)).toBeGreaterThan(dotRadius(40));
    expect(dotRadius(60_000)).toBe(dotRadius(30_000));
    expect(dotRadius(0)).toBeGreaterThan(2);
    expect(dotScale(1000, 15)).toBe(1);
    expect(dotScale(180, 15)).toBeLessThan(1);
    expect(dotScale(40, 15)).toBe(0.45);
  });

  it('finds the check under the pointer, also after the lanes have moved', () => {
    const width = 510;
    const x = laneX(25, width);
    expect(nearestDot(dots, x + 6, width, 0)?.milliseconds).toBeNull();
    expect(nearestDot(dots, x, width, 0)?.time).toBe(dots[2].time);
    // Fifteen seconds later the next check stands there.
    expect(nearestDot(dots, x, width, 15)?.time).toBe(dots[3].time);
    expect(nearestDot(dots, 200, width, 0)).toBeNull();
  });

  it('says in words what the last five minutes were like', () => {
    expect(dotsInWindow(dots, 0)).toHaveLength(3);
    expect(laneText(dots, 0)).toBe('3 checks in the last five minutes, 1 failed');
    expect(laneText(dots.slice(-1), 0)).toBe('1 check in the last five minutes, all answered');
    expect(laneText(dots, 400)).toBe('no checks in the last five minutes');
  });
});

describe('The requests on the lanes', () => {
  const request = (at: string, change: Partial<SiteRequest> = {}): SiteRequest => ({
    at,
    result: 'answered',
    milliseconds: 12.5,
    from: 'person',
    visit: false,
    country: null,
    ...change,
  });
  const traffic: SiteTraffic = {
    lastHour: { answered: 3, moved: 1, missing: 1, failed: 0 },
    lastDay: { people: 1, bots: 1, own: 0 },
    recent: [
      request('2026-12-21T11:54:00.000Z'),
      request('2026-12-21T11:59:40.250Z', { result: 'missing', from: 'bot', milliseconds: null }),
      request('2026-12-21T11:59:50.500Z', { visit: true, country: 'BG' }),
      // The edge's clock runs a little ahead of the receiver's.
      request('2026-12-21T12:00:01.000Z', { result: 'moved' }),
    ],
  };
  const requests = laneRequests(traffic, '2026-12-21T12:00:00Z');

  it('ages every request by the edge’s clock, and none below nothing', () => {
    expect(requests.map((item) => item.age)).toEqual([360, 19.75, 9.5, 0]);
    expect(requests[2]).toMatchObject({ result: 'answered', visit: true, country: 'BG' });
    expect(requests[1].milliseconds).toBeNull();
    expect(laneRequests(null, '2026-12-21T12:00:00Z')).toEqual([]);
  });

  it('finds a request under the pointer as it finds a check', () => {
    const x = laneX(9.5, 510);
    expect(nearestDot(requests, x + 3, 510, 0)?.country).toBe('BG');
  });

  it('says how many came and how they were answered', () => {
    expect(requestsText(requests, 0)).toBe(
      '3 requests in the last five minutes: 1 answered, 1 moved, 1 not found',
    );
    expect(requestsText(requests.slice(2, 3), 0)).toBe(
      '1 request in the last five minutes, all answered',
    );
    expect(requestsText(requests, 400)).toBe('no requests in the last five minutes');
  });
});
