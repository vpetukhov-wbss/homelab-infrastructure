import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { signal } from '@angular/core';
import { TestBed } from '@angular/core/testing';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { Visitors } from './contracts';
import { OWNER_KEY, ago, applyOwnerMark, isOwnerBrowser, validVisitors } from './visitors';
import { VisitorsPanel } from './visitors-panel';
import { VisitorsStore } from './visitors-store';

function snapshot(extra: Partial<Visitors> = {}): Visitors {
  return {
    schemaVersion: 1,
    generatedAt: '2026-12-12T12:00:00Z',
    total: 1234,
    lastDay: 5,
    countingSince: '2026-12-12T08:00:00Z',
    masked: true,
    recent: [
      {
        address: '198.51.x.x',
        lastSeen: '2026-12-12T11:57:00Z',
        client: 'Chrome · Windows',
        bot: false,
        visits: 2,
      },
      {
        address: '66.249.x.x',
        lastSeen: '2026-12-12T09:00:00Z',
        client: 'Googlebot',
        bot: true,
        visits: 12,
      },
    ],
    ...extra,
  };
}

function memoryStorage(): Storage {
  const items = new Map<string, string>();
  return {
    get length() {
      return items.size;
    },
    clear: () => items.clear(),
    getItem: (key) => items.get(key) ?? null,
    key: (index) => [...items.keys()][index] ?? null,
    removeItem: (key) => void items.delete(key),
    setItem: (key, value) => void items.set(key, value),
  };
}

describe('owner mark', () => {
  function run(href: string, storage: Storage | undefined) {
    const history = { state: { navigationId: 1 }, replaceState: vi.fn() };
    applyOwnerMark({ href }, history, storage);
    return history.replaceState;
  }

  it('marks the browser with ?me and keeps the rest of the address', () => {
    const storage = memoryStorage();
    const replace = run('https://pulse.example/machines?x=1&me#top', storage);
    expect(storage.getItem(OWNER_KEY)).toBe('1');
    expect(isOwnerBrowser(storage)).toBe(true);
    expect(replace).toHaveBeenCalledWith({ navigationId: 1 }, '', '/machines?x=1#top');
  });

  it('clears the mark with ?me=off', () => {
    const storage = memoryStorage();
    storage.setItem(OWNER_KEY, '1');
    const replace = run('https://pulse.example/?me=off', storage);
    expect(isOwnerBrowser(storage)).toBe(false);
    expect(replace).toHaveBeenCalledWith({ navigationId: 1 }, '', '/');
  });

  it('leaves an address without the parameter alone', () => {
    const storage = memoryStorage();
    expect(run('https://pulse.example/services?mean=1', storage)).not.toHaveBeenCalled();
    expect(isOwnerBrowser(storage)).toBe(false);
  });

  it('survives blocked storage', () => {
    const blocked = memoryStorage();
    blocked.setItem = () => {
      throw new DOMException('blocked', 'SecurityError');
    };
    blocked.getItem = blocked.setItem as unknown as Storage['getItem'];
    expect(run('https://pulse.example/?me', blocked)).toHaveBeenCalled();
    expect(isOwnerBrowser(blocked)).toBe(false);
    expect(isOwnerBrowser(undefined)).toBe(false);
  });
});

describe('visitors snapshot', () => {
  it('accepts the published shape and rejects anything else', () => {
    expect(validVisitors(snapshot())).toBe(true);
    expect(validVisitors(snapshot({ countingSince: null, recent: [] }))).toBe(true);
    expect(validVisitors(snapshot({ schemaVersion: 2 }))).toBe(false);
    expect(validVisitors(snapshot({ total: -1 }))).toBe(false);
    expect(validVisitors(snapshot({ lastDay: 1.5 }))).toBe(false);
    expect(validVisitors(snapshot({ generatedAt: 'soon' }))).toBe(false);
    expect(validVisitors({ ...snapshot(), recent: [{ address: '1.2.x.x' }] })).toBe(false);
    expect(validVisitors(null)).toBe(false);
  });

  it('tells the age by the receiver clock', () => {
    const now = '2026-12-12T12:00:00Z';
    expect(ago('2026-12-12T11:59:30Z', now)).toBe('just now');
    expect(ago('2026-12-12T12:00:05Z', now)).toBe('just now');
    expect(ago('2026-12-12T11:57:00Z', now)).toBe('3 min ago');
    expect(ago('2026-12-12T09:00:00Z', now)).toBe('3 h ago');
    expect(ago('2026-12-10T12:00:00Z', now)).toBe('2 d ago');
    expect(ago('garbage', now)).toBe('—');
  });
});

describe('VisitorsStore', () => {
  let http: HttpTestingController;

  beforeEach(() => {
    vi.useFakeTimers();
    TestBed.configureTestingModule({
      providers: [provideHttpClient(), provideHttpClientTesting()],
    });
    http = TestBed.inject(HttpTestingController);
  });

  afterEach(() => {
    http.verify();
    localStorage.clear();
    TestBed.resetTestingModule();
    vi.useRealTimers();
  });

  it('reports the page load, then reads the counts and keeps them through a failed read', () => {
    const store = TestBed.inject(VisitorsStore);
    const visit = http.expectOne({ method: 'POST', url: '/api/v1/visits' });
    expect(visit.request.body).toEqual({ owner: false });
    http.expectNone('/api/v1/visitors.json');
    visit.flush(null, { status: 204, statusText: 'No Content' });

    http.expectOne('/api/v1/visitors.json').flush(snapshot());
    expect(store.snapshot()?.total).toBe(1234);
    expect(store.unavailable()).toBe(false);

    vi.advanceTimersByTime(60_000);
    http.expectOne('/api/v1/visitors.json').flush('', { status: 503, statusText: 'Unavailable' });
    expect(store.snapshot()?.total).toBe(1234);
    expect(store.unavailable()).toBe(true);

    vi.advanceTimersByTime(60_000);
    http.expectOne('/api/v1/visitors.json').flush({ schemaVersion: 9 });
    expect(store.snapshot()?.total).toBe(1234);
  });

  it('tells the receiver when the browser is the owner, and reads even if the report fails', () => {
    localStorage.setItem(OWNER_KEY, '1');
    const store = TestBed.inject(VisitorsStore);
    const visit = http.expectOne({ method: 'POST', url: '/api/v1/visits' });
    expect(visit.request.body).toEqual({ owner: true });
    visit.flush('', { status: 503, statusText: 'Unavailable' });
    http.expectOne('/api/v1/visitors.json').flush(snapshot({ recent: [] }));
    expect(store.snapshot()?.recent).toEqual([]);
  });
});

describe('VisitorsPanel', () => {
  class FakeStore {
    readonly snapshot = signal<Visitors | undefined>(undefined);
    readonly unavailable = signal(false);
  }

  function render(store: FakeStore): HTMLElement {
    TestBed.configureTestingModule({ providers: [{ provide: VisitorsStore, useValue: store }] });
    const fixture = TestBed.createComponent(VisitorsPanel);
    fixture.detectChanges();
    return fixture.nativeElement as HTMLElement;
  }

  afterEach(() => TestBed.resetTestingModule());

  it('lists the visitors with the totals, the age and a bot mark', () => {
    const store = new FakeStore();
    store.snapshot.set(snapshot());
    const element = render(store);
    const rows = [...element.querySelectorAll('.visitor-list li')].map((row) =>
      [...row.querySelectorAll('span')].map((part) => part.textContent!.trim()).join(' '),
    );
    expect(rows).toEqual([
      '198.51.x.x 3 min ago Chrome · Windows ×2',
      '66.249.x.x 3 h ago Googlebot bot ×12',
    ]);
    expect(element.querySelector('.visitor-totals')!.textContent).toContain('1,234');
    expect(element.textContent).toContain('network part only');
  });

  it('says when the addresses are full, when there are none, and when the counts are unavailable', () => {
    const store = new FakeStore();
    store.unavailable.set(true);
    let element = render(store);
    expect(element.textContent).toContain('Visitors are temporarily unavailable.');
    TestBed.resetTestingModule();

    store.snapshot.set(snapshot({ masked: false, recent: [] }));
    element = render(store);
    expect(element.textContent).toContain("you are on the owner's network");
    expect(element.textContent).toContain('No visitors yet.');
  });
});
