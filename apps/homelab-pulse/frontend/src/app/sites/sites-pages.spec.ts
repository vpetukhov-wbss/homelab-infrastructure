import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { computed, signal } from '@angular/core';
import { TestBed } from '@angular/core/testing';
import { provideRouter } from '@angular/router';
import { RouterTestingHarness } from '@angular/router/testing';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { routes } from '../app.routes';
import { OverviewStore } from '../pulse/overview-store';
import {
  SecuritySnapshot,
  Site,
  SiteDetail,
  SiteHistory,
  SiteRequestCounts,
  SiteTraffic,
  SiteVisits,
  SiteWindow,
  Sites,
} from './sites-contracts';

/** Stands for the header's connection: the pages listen on it and read whether it is live. */
class FakeOverview {
  readonly live = signal(false);
  readonly status = computed(() => (this.live() ? 'Live' : 'Polling'));
  push: ((snapshot: Sites) => void) | undefined;
  pushSecurity: ((snapshot: SecuritySnapshot) => void) | undefined;

  listen<T>(event: string, handler: (payload: T) => void): () => void {
    if (event === 'SitesUpdated') {
      this.push = handler as unknown as (snapshot: Sites) => void;
      return () => (this.push = undefined);
    }
    if (event === 'SecurityUpdated') {
      this.pushSecurity = handler as unknown as (snapshot: SecuritySnapshot) => void;
      return () => (this.pushSecurity = undefined);
    }
    throw new Error(`Unexpected event: ${event}`);
  }
}

function at(seconds: number): string {
  return new Date(Date.parse('2026-12-21T12:00:00Z') + seconds * 1000).toISOString();
}

const DAY = 86_400;
type Change = Partial<Record<'first' | 'second' | 'inner', Partial<Site>>>;

/** What the owner is told. A stranger learns of `second` only its state, and of `inner` nothing. */
function owner(now = 0, change: Change = {}): Sites {
  const site: Site = {
    alias: 'first',
    name: 'First site',
    about: 'Open to all',
    icon: 'globe',
    access: 'public',
    detail: 'full',
    url: 'https://first.example.test/',
    node: 'controller',
    state: 'up',
    since: at(now - 2 * DAY),
    cause: null,
    lastCheck: {
      at: at(now - 8),
      milliseconds: 45,
      parts: { connect: 1, encrypt: 8, wait: 33, download: 3, lookup: 2 },
      directMilliseconds: 12,
    },
    recent: { at: at(now - 8), secondsBefore: [30, 15, 0], milliseconds: [44, 47, 45] },
    lastHour: { checks: 240, answered: 240 },
    uptime: { days: 3, checks: 17_280, answered: 17_279 },
    days: [...Array.from({ length: 27 }, () => null), 99.98, 100, 100],
    certificateExpiresAt: at(61 * DAY + 60),
    memory: { usedBytes: 268_435_456, limitBytes: 805_306_368 },
    runningSince: at(now - 6 * DAY),
    version: { name: 'abc1234', installedAt: at(-6 * DAY) },
    traffic: null,
  };
  const second: Site = {
    ...site,
    alias: 'second',
    name: 'Second site',
    icon: 'inbox',
    detail: 'status',
    url: 'https://second.example.test/',
  };
  const inner: Site = {
    ...site,
    alias: 'inner',
    name: 'Inner site',
    icon: 'archive',
    access: 'private',
    url: 'https://inner.example.test/',
    node: 'gateway',
  };
  return {
    schemaVersion: 1,
    publishedAt: at(now),
    generatedAt: at(now),
    owner: true,
    everySeconds: 15,
    countedAt: at(now - 3),
    sites: [
      { ...site, ...change.first },
      { ...second, ...change.second },
      { ...inner, ...change.inner },
    ],
  };
}

/** The same moment as the receiver tells it to a stranger; `listed` are private sites the owner chose to show. */
function stranger(now = 0, change: Change = {}, listed: string[] = []): Sites {
  const full = owner(now, change);
  const untold = {
    url: null,
    node: null,
    cause: null,
    memory: null,
    runningSince: null,
    version: null,
    traffic: null,
  };
  return {
    ...full,
    owner: false,
    sites: full.sites
      .filter((site) => site.access === 'public' || listed.includes(site.alias))
      .map((site) =>
        site.detail === 'full'
          ? site
          : {
              ...site,
              ...untold,
              lastCheck: site.lastCheck && { ...site.lastCheck, directMilliseconds: null },
            },
      ),
  };
}

function detail(alias: string, change: Partial<SiteDetail> = {}): SiteDetail {
  return {
    schemaVersion: 1,
    generatedAt: at(0),
    alias,
    containers: [
      {
        name: 'web',
        version: 'abc1234',
        state: 'running',
        startedAt: at(-6 * DAY),
        restarts: 1,
        memoryUsedBytes: 134_217_728,
        memoryLimitBytes: 536_870_912,
        cpuCores: 0.032,
        cpuLimitCores: 1,
        cpuLine: [0.03, 0.05, 0.032],
      },
      // The receiver has no fresh reading of this one.
      {
        name: 'store',
        version: null,
        state: 'unknown',
        startedAt: null,
        restarts: null,
        memoryUsedBytes: null,
        memoryLimitBytes: null,
        cpuCores: null,
        cpuLimitCores: null,
        cpuLine: [],
      },
    ],
    days: Array.from({ length: 90 }, (_, day) => ({
      day: at((day - 89) * DAY).slice(0, 10),
      checks: day < 87 ? 0 : 5760,
      answered: day < 87 ? 0 : day === 87 ? 5759 : 5760,
    })),
    outages: [],
    records: {
      countingSince: at(-2 * DAY),
      fastest: { milliseconds: 31, at: at(-DAY) },
      slowest: { milliseconds: 1240, at: at(-DAY - 60) },
      longestRun: { startedAt: at(-2 * DAY), endedAt: null },
    },
    visits: null,
    ...change,
  };
}

function history(
  alias: string,
  window: SiteWindow = '1h',
  requests: SiteRequestCounts | null = null,
): SiteHistory {
  const answered = { checks: 4, failed: 1, steps: [0, 0, 3, 0, 0], median: 45, p90: 47, requests };
  const nobody = {
    checks: 0,
    failed: 0,
    steps: [0, 0, 0, 0, 0],
    median: null,
    p90: null,
    requests: null,
  };
  return {
    schemaVersion: 1,
    generatedAt: at(0),
    alias,
    window,
    bucketSeconds: 60,
    edges: [25, 38, 57, 85],
    buckets: [
      { startedAt: at(-120), ...nobody },
      { startedAt: at(-60), ...answered },
    ],
  };
}

const list = '/api/v1/sites.json';
const securityList = '/api/v1/security.json';
const noSecurity: SecuritySnapshot = { recent: [], home: null };
let overview: FakeOverview;
let http: HttpTestingController;
let harness: RouterTestingHarness;

const root = () => harness.fixture.nativeElement as HTMLElement;
/** What stands on the page, with the spaces a reader sees. */
const read = (element: Element | null | undefined) =>
  (element?.textContent ?? '').replace(/\s+/g, ' ').trim();
const text = () => read(root());
const all = (selector: string) => Array.from(root().querySelectorAll(selector), read);
const card = (name: string) =>
  Array.from(root().querySelectorAll('app-site-card')).find((item) =>
    read(item.querySelector('h3')).includes(name),
  );
const panel = (heading: string) =>
  Array.from(root().querySelectorAll('.panel')).find((item) =>
    read(item.querySelector('h2')).includes(heading),
  );

/** Lets what was answered reach the page: a resource passes it on in a later turn. */
async function settle(): Promise<void> {
  for (let turn = 0; turn < 4; turn++) {
    TestBed.tick();
    await Promise.resolve();
  }
  harness.detectChanges();
}

async function open(address: string): Promise<void> {
  harness = await RouterTestingHarness.create();
  await harness.navigateByUrl(address);
  await settle();
}

async function answer(snapshot: Sites, security: SecuritySnapshot = noSecurity): Promise<void> {
  http.expectOne(list).flush(snapshot);
  http.expectOne(securityList).flush(security);
  await settle();
}

async function wait(seconds: number): Promise<void> {
  vi.advanceTimersByTime(seconds * 1000);
  await settle();
}

beforeEach(() => {
  vi.stubEnv('TZ', 'Europe/Sofia');
  vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'performance'] });
  // jsdom has no canvas; the lanes are left undrawn, their words and numbers are not.
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(null);
  overview = new FakeOverview();
  TestBed.configureTestingModule({
    providers: [
      provideHttpClient(),
      provideHttpClientTesting(),
      provideRouter(routes),
      { provide: OverviewStore, useValue: overview },
    ],
  });
  http = TestBed.inject(HttpTestingController);
});

afterEach(() => {
  TestBed.resetTestingModule();
  vi.useRealTimers();
  vi.restoreAllMocks();
  vi.unstubAllEnvs();
});

describe('The page with every site', () => {
  beforeEach(() => open('/sites'));

  it('shows the owner every site, the private ones in a group of their own', async () => {
    expect(text()).toContain('Loading sites');
    await answer(owner());

    expect(all('.site-rail a')).toEqual([
      'All sites',
      'First site, up',
      'Second site, up',
      'Inner site, up',
    ]);
    expect(root().querySelector('.site-rail [aria-current="page"]')?.textContent).toBe('All sites');
    expect(all('.site-rail-lock')).toHaveLength(1);
    expect(all('.site-head .chip')).toEqual(['3 of 3 up']);
    expect(all('.site-group h2')).toEqual(['Open to everyone', 'Private, only over WireGuard']);
    expect(text()).toContain('checked every 15 seconds');

    const first = read(card('First site'));
    expect(first).toContain('45 ms');
    expect(first).toContain('No outage for2 days');
    expect(first).toContain('Memory256 MiB');
    expect(first).toContain('Running for6 days');
    expect(first).toContain('Counting since 19 Dec99.99% up'); // 100 would hide a failed check
    expect(card('First site')?.querySelectorAll('.day-bar.none')).toHaveLength(27);
    expect(card('Inner site')?.querySelector('h3 a')?.getAttribute('href')).toBe('/sites/inner');
  });

  it('shows a stranger the public sites alone, and of one of them only its state and speed', async () => {
    await answer(stranger());

    expect(text()).toContain('The sites the lab opens to everyone');
    expect(all('.site-head .chip')).toEqual(['2 of 2 up']);
    expect(all('.site-group h2')).toEqual(['Open to everyone']);
    expect(root().innerHTML).not.toMatch(/inner|private|only over WireGuard/i);

    const second = card('Second site');
    expect(read(second)).toContain('45 ms');
    expect(read(second)).toContain('99.99% up');
    expect(read(second)).not.toMatch(/Memory|Running for/);
    expect(second?.querySelector('.open')).toBeNull();
    expect(read(card('First site'))).toContain('Memory');
    expect(card('First site')?.querySelector('.open')).not.toBeNull();
  });

  it('shows a stranger a private site the owner listed, under the private heading and with its state alone', async () => {
    await answer(stranger(0, { inner: { detail: 'status' } }, ['inner']));

    expect(text()).toContain('and the status of the private ones it shows');
    expect(all('.site-head .chip')).toEqual(['3 of 3 up']);
    expect(all('.site-group h2')).toEqual(['Open to everyone', 'Private, only over WireGuard']);
    expect(all('.site-rail-lock')).toHaveLength(1);

    const inner = card('Inner site');
    expect(read(inner)).toContain('45 ms');
    expect(read(inner)).not.toMatch(/Memory|Running for/);
    expect(inner?.querySelector('.open')).toBeNull();
    expect(inner?.classList.contains('private')).toBe(true);
  });

  it('says in words what is down, since when and what stood in the way', async () => {
    const failed = { at: at(-8), milliseconds: null, parts: null };
    const down = { state: 'down' as const, since: at(-26 * 60) };
    await answer(
      owner(0, {
        first: { ...down, cause: 'path', lastCheck: { ...failed, directMilliseconds: 12 } },
        second: { lastCheck: { ...failed, directMilliseconds: 11 } },
        inner: { ...down, cause: 'app', lastCheck: { ...failed, directMilliseconds: null } },
      }),
    );

    expect(all('.site-head .chip')).toEqual(['1 of 3 up, 2 down']);
    expect(read(card('First site'))).toContain('Down for 26 min');
    expect(read(card('First site'))).toContain('The edge could not reach the app');
    expect(read(card('First site'))).toContain('Asked directly, the app answers in 12 ms');
    expect(read(card('Inner site'))).toContain('The app did not answer as it should');
    expect(read(card('Inner site'))).not.toContain('Asked directly');
    // One failed check is not an outage yet.
    expect(read(card('Second site'))).toContain('One check failedone more in a row');
    expect(text()).not.toContain('The edge server does not answer');

    await wait(60);
    expect(read(card('First site'))).toContain('Down for 27 min');
  });

  it('tells an edge server that is off from sites that are', async () => {
    const down = {
      state: 'down' as const,
      since: at(-600),
      cause: 'edge' as const,
      lastCheck: { at: at(-8), milliseconds: null, parts: null, directMilliseconds: 12 },
    };
    await answer(owner(0, { first: down, second: down, inner: down }));
    expect(text()).toContain('The edge server does not answer, so 3 sites cannot be opened.');
    expect(text()).toContain('3 apps behind it still answer when asked directly.');
  });

  it('takes what is pushed, and does not go back to an older answer that arrives after it', async () => {
    await answer(owner());
    overview.push?.(owner(15, { first: { state: 'down', since: at(0) } }));
    await settle();
    expect(all('.site-head .chip')).toEqual(['2 of 3 up, 1 down']);

    // The next look at the receiver was asked before the push and answers after it.
    await wait(15);
    await answer(owner(10));
    expect(all('.site-head .chip')).toEqual(['2 of 3 up, 1 down']);
  });

  it('does not let a connection opened as a stranger take turns with the answers to the owner', async () => {
    await answer(stranger());
    await wait(15);
    await answer(owner(15)); // the reader has just come in through WireGuard
    expect(all('.site-group h2')).toHaveLength(2);
    overview.push?.(stranger(30));
    await settle();
    expect(all('.site-group h2')).toHaveLength(2);

    await wait(15);
    await answer(stranger(45)); // and has left it again
    expect(all('.site-group h2')).toHaveLength(1);
  });

  it('knows of no site whether it works when nothing was heard for a minute and a half', async () => {
    await answer(owner());
    expect(text()).toContain('Last check 8 s ago');
    for (let look = 0; look < 7; look++) {
      await wait(15);
      http.expectOne(list).flush('', { status: 503, statusText: 'Unavailable' });
      await settle();
    }
    expect(all('.site-head .chip')).toEqual(['No site was checked lately']);
    expect(text()).toContain('Last check 1 min ago');
    expect(text()).toContain('Connection interrupted');
    expect(read(card('First site'))).toContain('Not checked lately');
    expect(read(card('First site'))).not.toContain('No outage for');
  });

  it('gives no number where nothing was measured yet', async () => {
    const nothing: Partial<Site> = {
      state: 'unknown',
      since: null,
      lastCheck: null,
      recent: null,
      lastHour: { checks: 0, answered: 0 },
      uptime: { days: 0, checks: 0, answered: 0 },
      days: Array.from({ length: 30 }, () => null),
      certificateExpiresAt: null,
      memory: null,
      runningSince: null,
      version: null,
    };
    await answer(owner(0, { first: nothing }));
    const first = card('First site');
    expect(read(first)).toContain('Not checked yet');
    expect(read(first)).toContain('No checks counted yet');
    expect(read(first)).not.toMatch(/%|\bms\b|Memory|Running for|No outage/);
    expect(first?.querySelectorAll('.day-bar.none')).toHaveLength(30);
    expect(first?.querySelector('app-spark-line')).toBeNull();
    expect(all('app-lanes-panel .lane')[0]).toContain('no checks in the last five minutes');
    expect(all('app-lanes-panel .lane')[0]).toContain('requests not counted');
  });

  it('says so when the first answer does not come, and asks again on request', async () => {
    http.expectOne(list).flush('', { status: 503, statusText: 'Unavailable' });
    await settle();
    expect(text()).toContain('Site readings are temporarily unavailable.');
    root().querySelector<HTMLButtonElement>('.site-content button')?.click();
    await answer(owner());
    expect(all('.site-head .chip')).toEqual(['3 of 3 up']);
    expect(text()).not.toContain('unavailable');
  });

  it('asks again when the connection comes back', async () => {
    await answer(owner());
    overview.live.set(true);
    await settle();
    await answer(owner(4, { inner: { state: 'down', since: at(0) } }));
    expect(all('.site-head .chip')).toEqual(['2 of 3 up, 1 down']);
  });

  it('draws an arc for a ban fail2ban just made, by the country of the address banned', async () => {
    const animate = vi.fn(() => ({ cancel: () => undefined }));
    Object.defineProperty(Element.prototype, 'animate', { value: animate, configurable: true });
    try {
      await answer(owner(), { recent: [{ jail: 'sshd', country: 'US', at: at(-60) }], home: 'BG' });
      const map = () => root().querySelector('app-attacks-panel')!;
      // What was there when the bans were first seen has not just been made.
      expect(map().querySelectorAll('.arc')).toHaveLength(0);
      expect(read(map())).toContain('United States');

      overview.pushSecurity?.({
        recent: [
          { jail: 'sshd', country: 'US', at: at(-60) },
          { jail: 'sshd', country: 'US', at: at(0) },
        ],
        home: 'BG',
      });
      await settle();
      expect(map().querySelectorAll('.arc')).toHaveLength(1);
    } finally {
      delete (Element.prototype as Partial<Element>).animate;
    }
  });

  it('shows a stranger the same map of fail2ban’s own bans as the owner', async () => {
    await answer(stranger(), {
      recent: [{ jail: 'sshd', country: 'US', at: at(-60) }],
      home: 'BG',
    });
    expect(read(root().querySelector('app-attacks-panel'))).toContain('United States');
  });
});

describe('The page of one site', () => {
  const address = (alias: string) => `/api/v1/sites/${alias}.json`;
  const window = (alias: string, name: SiteWindow = '1h') => `/api/v1/sites/${alias}/${name}.json`;

  async function readings(alias: string, change: Partial<SiteDetail> = {}): Promise<void> {
    http.expectOne(address(alias)).flush(detail(alias, change));
    http.expectOne(window(alias)).flush(history(alias));
    await settle();
  }

  it('shows the owner what was measured', async () => {
    await open('/sites/inner');
    await answer(owner());
    await readings('inner');

    expect(read(root().querySelector('h1'))).toBe('Inner site');
    expect(document.title).toBe('Inner site · HomeLab Pulse');
    expect(root().querySelector('.site-rail [aria-current="page"]')?.textContent).toContain(
      'Inner site',
    );
    expect(all('.site-head .chip')).toEqual([
      'No outage seen since 19 Dec, 14:00',
      'Only over WireGuard',
      'Version abc1234 since 15 Dec',
    ]);
    expect(all('.tiles .stat')).toEqual([
      'Answers in45 msthe last check, 8 s ago',
      'Straight to the app12 msthe same page without the edge',
      'In the last hour240/240checks answered, one every 15 seconds',
      'Uptime99.99%Counting since 19 Dec',
      'Certificate61 daysleft, until 20 Feb',
    ]);

    // It runs on the edge itself, so its checks go through no tunnel.
    expect(all('app-path-panel .stop strong')).toEqual([
      'Pulse’s check',
      'Edge proxy',
      'gateway',
      'Inner site',
    ]);
    expect(all('app-path-panel .site-legend li').slice(0, 4)).toEqual([
      'Connecting1 ms',
      'Encrypting8 ms',
      'Waiting for the answer33 ms',
      'Download3 ms',
    ]);

    const boxes = Array.from(panel('What it runs on')!.querySelectorAll('li'), read);
    expect(boxes[0]).toBe(
      'webrunning for 6 days, restarted 1 time128 MiB of 512 MiB3.2% of a coreversion abc1234',
    );
    expect(boxes[1]).toBe('storeno reading now');

    expect(Array.from(panel('Records')!.querySelectorAll('li'), read)).toEqual([
      'Fastest answer 31 ms 20 Dec, 14:00',
      'Slowest answer 1,240 ms 20 Dec, 13:59',
      'Longest run without an outage 2 days and still going',
      'Counting since 19 Dec, 14:00',
    ]);
    const days = panel('Last 90 days')!;
    expect(days.querySelectorAll('.day-strip .none')).toHaveLength(87);
    expect(days.querySelectorAll('.day-strip .part')).toHaveLength(1);
    expect(days.querySelectorAll('.day-strip .full')).toHaveLength(2);
    expect(read(days)).toContain('No outage seen since 19 Dec, 14:00.');
  });

  it('shows a stranger no machine, container, version or cause of a site with only its state', async () => {
    await open('/sites/second');
    await answer(stranger(0, { second: { state: 'down', since: at(-600), cause: 'path' } }));
    await readings('second', {
      containers: null,
      outages: [{ startedAt: at(-600), endedAt: null, cause: null }],
    });

    expect(all('.site-head .chip')).toEqual(['Down since 21 Dec, 13:50', 'Public']);
    expect(all('.tiles h2')).not.toContain('Straight to the app');
    expect(all('app-path-panel .stop strong')).toContain('Host');
    expect(root().querySelectorAll('app-path-panel .broken')).toHaveLength(0);
    expect(root().querySelector('app-containers-panel')).toBeNull();
    expect(read(panel('Last 90 days'))).toContain(
      'The site did not answer as it should10 min so far',
    );
    expect(panel('Response time')?.querySelector('.heat')).not.toBeNull();
    expect(root().innerHTML).not.toMatch(/inner|controller|gateway|abc1234|Open the site/i);
  });

  it('tells a stranger that a private site the owner listed is only over WireGuard, and gives no way in', async () => {
    await open('/sites/inner');
    await answer(stranger(0, { inner: { detail: 'status' } }, ['inner']));
    await readings('inner', { containers: null });

    expect(read(root().querySelector('h1'))).toBe('Inner site');
    expect(all('.site-head .chip')).toContain('Only over WireGuard');
    expect(all('.site-head .chip')).not.toContain('Public');
    expect(root().querySelector('.site-head .button')).toBeNull();
    expect(root().querySelector('app-containers-panel')).toBeNull();
    expect(root().innerHTML).not.toMatch(/controller|gateway|abc1234|inner\.example/i);
  });

  it('asks nothing about an address that is no site of this reader', async () => {
    await open('/sites/inner');
    await answer(stranger());
    http.verify();
    expect(read(root().querySelector('h1'))).toBe('No such site');
    expect(text()).toContain('There is no site at this address.');
  });

  it('marks where a check stopped, and says whether the app itself still answers', async () => {
    await open('/sites/first');
    await answer(
      owner(0, {
        first: {
          state: 'down',
          since: at(-60),
          cause: 'path',
          lastCheck: { at: at(-8), milliseconds: null, parts: null, directMilliseconds: 12 },
        },
      }),
    );
    expect(all('app-path-panel .broken strong')).toEqual(['Tunnel']);
    expect(all('app-path-panel .beyond strong')).toEqual(['controller', 'First site']);
    expect(read(root().querySelector('app-path-panel .outcome'))).toBe(
      'The edge could not reach the app. Asked directly, the app still answers in 12 ms.',
    );
  });

  it('does not call an answer lost when only the parts of its time are', async () => {
    await open('/sites/first');
    const lastCheck = { ...owner().sites[0].lastCheck!, parts: null };
    await answer(owner(0, { first: { lastCheck } }));
    expect(read(root().querySelector('app-path-panel'))).not.toContain('failed');
    expect(read(root().querySelector('app-path-panel .outcome'))).toContain('with the next check');
  });

  it('asks again when there is a new check, and not before', async () => {
    await open('/sites/first');
    await answer(owner());
    await readings('first');

    await wait(15);
    await answer({ ...owner(), generatedAt: at(15) }); // nobody has checked since
    http.verify();

    overview.push?.(owner(15));
    await settle();
    await readings('first');

    // A day changes too little for every check: once a minute is enough.
    root().querySelectorAll<HTMLButtonElement>('.segments button')[1].click();
    await settle();
    http.expectOne(window('first', '24h')).flush(history('first', '24h'));
    await settle();
    for (const seconds of [30, 45, 60]) {
      await wait(15);
      await answer(owner(seconds));
      http.expectOne(address('first')).flush(detail('first'));
      http.expectNone(window('first', '24h'));
    }
    await wait(15);
    await answer(owner(75));
    http.expectOne(address('first')).flush(detail('first'));
    http.expectOne(window('first', '24h')).flush(history('first', '24h'));
    http.verify();
  });

  it('keeps the last good answer when the next one fails', async () => {
    await open('/sites/first');
    await answer(owner());
    await readings('first');
    overview.push?.(owner(15));
    await settle();
    for (const url of [address('first'), window('first')]) {
      http.expectOne(url).flush('', { status: 503, statusText: 'Unavailable' });
    }
    await settle();
    expect(panel('What it runs on')).toBeDefined();
    expect(panel('Response time')?.querySelector('.heat')).not.toBeNull();
  });

  it('says so when a part of it cannot be read, and shows the rest', async () => {
    await open('/sites/first');
    await answer(owner());
    for (const url of [address('first'), window('first')]) {
      http.expectOne(url).flush('', { status: 503, statusText: 'Unavailable' });
    }
    await settle();
    expect(text()).toContain('The rest of this page is temporarily unavailable.');
    expect(text()).toContain('This history is temporarily unavailable.');
    expect(all('.tiles .stat')[0]).toContain('45 ms');
    root().querySelector<HTMLButtonElement>('.grid .empty button')?.click();
    await settle();
    http.expectOne(address('first')).flush(detail('first'));
    await settle();
    expect(panel('What it runs on')).toBeDefined();
  });

  it('goes through the window and the days with the arrow keys, and says what it finds', async () => {
    await open('/sites/first');
    await answer(owner());
    await readings('first');
    const press = async (heading: string, key: string) => {
      panel(heading)!
        .querySelector('.plot')!
        .dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }));
      await settle();
      return read(panel(heading)!.querySelector('[role="status"]'));
    };

    expect(await press('Response time', 'ArrowLeft')).toBe(
      '13:59: middle answer 45 ms, 4 checks, 1 failed',
    );
    expect(await press('Response time', 'ArrowLeft')).toBe('13:58: no checks');
    expect(await press('Last 90 days', 'ArrowLeft')).toBe(
      '21 Dec: 100% up, 5760 of 5760 checks answered',
    );
    expect(await press('Last 90 days', 'ArrowLeft')).toBe(
      '20 Dec: 100% up, 5760 of 5760 checks answered',
    );
    expect(await press('Last 90 days', 'ArrowLeft')).toBe(
      '19 Dec: 99.98% up, 5759 of 5760 checks answered',
    );
    expect(await press('Last 90 days', 'ArrowLeft')).toBe('18 Dec: no checks');
  });
});

describe('The visits', () => {
  const some: SiteRequestCounts = { answered: 3, moved: 0, missing: 1, failed: 0 };

  function traffic(now = 0, change: Partial<SiteTraffic> = {}): SiteTraffic {
    return {
      lastHour: { answered: 120, moved: 4, missing: 10, failed: 1 },
      lastDay: { people: 12, bots: 30, own: 2 },
      recent: [
        {
          at: at(now - 40),
          result: 'answered',
          milliseconds: 12,
          from: 'person',
          visit: true,
          country: 'DE',
        },
        {
          at: at(now - 20),
          result: 'missing',
          milliseconds: 3,
          from: 'bot',
          visit: false,
          country: 'US',
        },
      ],
      ...change,
    };
  }

  /** Counted for 18 days: the hours before are not counted, and so are no quiet ones. */
  function visits(change: Partial<SiteVisits> = {}): SiteVisits {
    const hours: (number | null)[] = Array.from({ length: 672 }, (_, hour) =>
      hour < 420 ? null : 0,
    );
    hours[671] = 5; // Monday 12:00 UTC, the hour that goes on now
    hours[647] = 2; // Sunday 12:00 UTC
    return {
      countingSince: at(-18 * DAY).slice(0, 10),
      countries: [
        { country: 'BG', people: 8 },
        { country: 'DE', people: 3 },
        { country: 'US', people: 1 },
      ],
      hoursFrom: at(-671 * 3600),
      hours,
      busiest: { requests: 42, at: at(-DAY) },
      seen: [
        { country: 'BG', lastDay: at(0).slice(0, 10) },
        { country: 'US', lastDay: at(-3 * DAY).slice(0, 10) },
        { country: 'DE', lastDay: at(-DAY).slice(0, 10) },
      ],
      home: 'BG',
      ...change,
    };
  }

  const counting = (now = 0) =>
    owner(now, { first: { traffic: traffic(now) }, inner: { traffic: traffic(now) } });

  async function readings(alias: string, change: Partial<SiteDetail> = {}): Promise<void> {
    http.expectOne(`/api/v1/sites/${alias}.json`).flush(detail(alias, change));
    http.expectOne(`/api/v1/sites/${alias}/1h.json`).flush(history(alias, '1h', some));
    await settle();
  }

  /** A panel by the name of its element: a tile can have the same heading. */
  const part = (name: string) => root().querySelector(name);
  const press = async (name: string, key: string) => {
    part(name)!
      .querySelector('.plot')!
      .dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true }));
    await settle();
    return read(part(name)!.querySelector('[role="status"]'));
  };

  it('puts every request on its site’s lane, and counts those of the last hour', async () => {
    await open('/sites');
    await answer(counting());

    const lanes = all('app-lanes-panel .lane');
    expect(lanes[0]).toContain(
      '2 requests in the last five minutes: 1 answered, 1 not found; 3 checks in the last five minutes, all answered',
    );
    expect(lanes[0]).toContain('135 requests in the last hour');
    expect(lanes[1]).toContain('requests not counted');
    expect(all('app-lanes-panel .site-legend li')).toEqual([
      'Answered',
      'Moved',
      'Not found',
      'Failed',
      'Check',
      'Failed check',
    ]);
    expect(read(card('First site'))).toContain('Visits in 24 h44');
    expect(read(card('First site'))).not.toContain('No outage for');
    expect(read(card('Second site'))).toContain('No outage for2 days');
  });

  it('says nothing of requests where none are counted', async () => {
    await open('/sites');
    await answer(owner());
    expect(text()).toContain('Each tick is one of the lab’s own checks.');
    expect(all('app-lanes-panel .site-legend li')).toEqual(['Check', 'Failed check']);
  });

  it('shows the owner who came to a public site, from where and when', async () => {
    await open('/sites/first');
    await answer(counting());
    await readings('first', { visits: visits() });

    expect(all('.tiles .stat')).toEqual([
      'Answers in45 msthe last check, 8 s ago',
      'Straight to the app12 msthe same page without the edge',
      'Visits in 24 h4412 people, 30 bots, 2 from your devices',
      'Requests135in the last hour, 4 moved, 10 not found, 1 failed',
      'Uptime99.99%Counting since 19 Dec',
      'Certificate61 daysleft, until 20 Feb',
    ]);
    expect(text()).not.toMatch(/not published|not counted\./);

    const requests = 'app-requests-panel';
    expect(await press(requests, 'ArrowLeft')).toBe('13:59: 4 requests, 3 answered, 1 not found');
    expect(await press(requests, 'ArrowLeft')).toBe('13:58: not counted');
    expect(all('app-requests-panel .site-legend li')).toContain('Not counted');

    const world = part('app-world-panel')!;
    expect(read(world)).toContain('Last 7 days, people only, by the country each address');
    expect(Array.from(world.querySelectorAll('.rank li'), read)).toEqual([
      'Bulgaria8',
      'Germany3',
      'United States1',
    ]);
    expect(world.querySelectorAll('circle.country')).toHaveLength(3);
    expect(world.querySelectorAll('circle.home')).toHaveLength(1);

    const week = part('app-week-panel')!;
    expect(read(week)).toContain('Since 3 Dec, people’s visits by weekday and hour');
    expect(week.querySelectorAll('.hour')).toHaveLength(168);
    const hours = 'app-week-panel';
    expect(await press(hours, 'ArrowRight')).toBe('Monday 14:00: 5 visits in 2 weeks');
    expect(await press(hours, 'ArrowDown')).toBe('Tuesday 14:00: 0 visits in one week');
    expect(await press(hours, 'ArrowLeft')).toBe('Tuesday 13:00: 0 visits in one week');

    expect(Array.from(panel('Records')!.querySelectorAll('li'), read)).toEqual([
      'Fastest answer 31 ms 20 Dec, 14:00',
      'Slowest answer 1,240 ms 20 Dec, 13:59',
      'Busiest minute 42 requests 20 Dec, 14:00',
      'Longest run without an outage 2 days and still going',
      'Farthest visitor United States, 9,200 km last on 18 Dec',
      'Counting since 19 Dec, 14:00',
    ]);
  });

  it('draws an arc for a person who comes while the page is open', async () => {
    // A browser that animates: what moves on the page is let go at once.
    const animate = vi.fn(() => ({ cancel: () => undefined }));
    Object.defineProperty(Element.prototype, 'animate', { value: animate, configurable: true });
    try {
      await open('/sites/first');
      await answer(counting());
      await readings('first', { visits: visits() });
      const world = () => part('app-world-panel')!;
      // What was there when the page opened has not just come.
      expect(world().querySelectorAll('.arc')).toHaveLength(0);

      const came = traffic(15);
      came.recent.push(
        {
          at: at(12),
          result: 'missing',
          milliseconds: 4,
          from: 'bot',
          visit: true,
          country: 'CN',
        },
        {
          at: at(13),
          result: 'answered',
          milliseconds: 20,
          from: 'person',
          visit: true,
          country: 'US',
        },
      );
      overview.push?.(owner(15, { first: { traffic: came } }));
      await settle();
      http.match(() => true);
      // The map is of where people come from: the bot's request has a country, but no arc there.
      expect(world().querySelectorAll('.arc')).toHaveLength(1);
    } finally {
      delete (Element.prototype as Partial<Element>).animate;
    }
  });

  const globe = () => root().querySelector('app-globe-panel');
  const onGlobe = () => all('app-globe-panel .rank li');

  it('puts every visitor’s request on the globe half a minute after it came', async () => {
    await open('/sites');
    await answer(counting(), { recent: [], home: 'BG' });
    // The person from Germany came 40 seconds ago, the bot 20: only the person has had its turn.
    expect(onGlobe()).toEqual([
      'Germany, First site · a person · answered, 13:59:20',
      'Germany, Inner site · a person · answered, 13:59:20',
    ]);
    expect(globe()?.querySelector('[role="img"]')?.getAttribute('aria-label')).toBe(
      'A globe with 2 requests of visitors in the last five minutes, from one country; the latest came from Germany.',
    );
    expect(read(globe())).toContain('to a counted site');

    await wait(5);
    expect(onGlobe()).toEqual([
      'United States, First site · a bot · not found, 13:59:40',
      'United States, Inner site · a bot · not found, 13:59:40',
      'Germany, First site · a person · answered, 13:59:20',
      'Germany, Inner site · a person · answered, 13:59:20',
    ]);
  });

  it('shows a stranger on the globe only the requests to the sites whose visits are open', async () => {
    await open('/sites');
    await answer(stranger(0, { first: { traffic: traffic() } }), { recent: [], home: 'BG' });
    expect(onGlobe()).toEqual(['Germany, First site · a person · answered, 13:59:20']);
    expect(read(globe())).toContain('to a site whose visits are open to all');
    expect(read(globe())).not.toMatch(/Inner|Second/);
  });

  it('lists the alike requests of one second on the globe once, with how many they were', async () => {
    const page = traffic(0, {
      recent: [0, 120, 340].map((ms) => ({
        at: new Date(Date.parse(at(-40)) + ms).toISOString(),
        result: 'answered' as const,
        milliseconds: 12,
        from: 'person' as const,
        visit: ms === 0,
        country: 'DE',
      })),
    });
    await open('/sites');
    await answer(owner(0, { first: { traffic: page } }), { recent: [], home: 'BG' });
    expect(onGlobe()).toEqual(['Germany ×3, First site · a person · answered, 13:59:20']);
  });

  it('leaves the lab’s own requests off the globe', async () => {
    const own = traffic(0, {
      recent: [
        {
          at: at(-30),
          result: 'answered',
          milliseconds: 5,
          from: 'own',
          visit: true,
          country: null,
        },
      ],
    });
    await open('/sites');
    await answer(owner(0, { first: { traffic: own } }), { recent: [], home: 'BG' });
    expect(onGlobe()).toEqual([]);
    expect(read(globe())).toContain('No visitors’ requests in the last five minutes.');
  });

  it('has no globe while the lab’s country, where the arcs end, is not known', async () => {
    await open('/sites');
    await answer(counting());
    expect(globe()).toBeNull();
    expect(root().querySelector('app-lanes-panel')).not.toBeNull();
  });

  it('tells a stranger nothing of who comes to a site with only its state', async () => {
    await open('/sites/second');
    await answer(stranger(0, { first: { traffic: traffic() } }));
    await readings('second', { containers: null });

    expect(text()).toContain('Visits to this site are not published.');
    expect(all('.tiles h2')).toContain('In the last hour');
    for (const name of ['app-requests-panel', 'app-world-panel', 'app-week-panel']) {
      expect(root().querySelector(name)).toBeNull();
    }
    expect(text()).not.toMatch(/Visits in|Busiest|Farthest/);
  });

  it('shows a stranger who comes to an open site, and calls the owner’s devices the lab', async () => {
    await open('/sites/first');
    await answer(stranger(0, { first: { traffic: traffic() } }));
    await readings('first', { visits: visits() });
    expect(all('.tiles .stat')[2]).toBe(
      'Visits in 24 h4412 people, 30 bots, 2 from the lab itself',
    );
    expect(part('app-world-panel')).not.toBeNull();
  });

  it('shows the owner the requests of a private site, but no map of where they came from', async () => {
    await open('/sites/inner');
    await answer(counting());
    await readings('inner', { visits: visits({ countries: [], seen: [] }) });

    expect(part('app-requests-panel')).not.toBeNull();
    expect(part('app-world-panel')).toBeNull();
    expect(part('app-week-panel')).toBeNull();
    expect(read(panel('Records'))).not.toContain('Farthest visitor');
  });

  it('says why a site has no visits on its page', async () => {
    await open('/sites/first');
    await answer(owner());
    await readings('first');
    expect(text()).toContain('Visits to this site are not counted.');

    await wait(15);
    await answer(owner(15));
    http.expectOne('/api/v1/sites/first.json').flush(detail('first', { visits: visits() }));
    await settle();
    expect(text()).toContain('The count of the visits has not come for a while.');
    expect(all('.tiles h2')).toContain('In the last hour');
    // What was counted before is still there.
    expect(part('app-world-panel')).not.toBeNull();
  });
});
