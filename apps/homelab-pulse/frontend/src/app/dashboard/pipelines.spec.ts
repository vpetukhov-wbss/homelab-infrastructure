import { provideHttpClient } from '@angular/common/http';
import { HttpTestingController, provideHttpClientTesting } from '@angular/common/http/testing';
import { computed, signal } from '@angular/core';
import { ComponentFixture, TestBed } from '@angular/core/testing';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { Pipeline, Pipelines } from '../pulse/contracts';
import { OverviewStore } from '../pulse/overview-store';
import { PipelinesPage } from './pipelines';

const url = '/api/v1/pipelines.json';

/** Stands for the header's connection: the page listens on it and reads whether it is live. */
class FakeOverview {
  readonly live = signal(false);
  readonly status = computed(() => (this.live() ? 'Live' : 'Polling'));
  handler: ((snapshot: Pipelines) => void) | undefined;

  listen(event: string, handler: (snapshot: Pipelines) => void): () => void {
    expect(event).toBe('PipelinesUpdated');
    this.handler = handler;
    return () => (this.handler = undefined);
  }
}

function at(seconds: number): string {
  return new Date(Date.parse('2026-01-27T12:00:00Z') + seconds * 1000).toISOString();
}

const ci = {
  windowDays: 7,
  succeeded: 4,
  medianSeconds: 95,
  slowestSeconds: 130,
  recent: [],
  active: [],
};

/** pulse publishes everything; site only its releases: no names, no failures. */
function running(generatedAt: string): Pipelines {
  const pulse: Pipeline = {
    alias: 'pulse',
    node: 'edge',
    status: 'available',
    observedAt: generatedAt,
    state: 'running',
    ci: {
      ...ci,
      runs: 5,
      failed: 1,
      cancelled: 0,
      successRate: 80,
      recent: [
        {
          workflows: ['ci'],
          commit: '1111111',
          result: 'success',
          startedAt: at(-3600),
          seconds: 95,
        },
        {
          workflows: ['ci'],
          commit: '2222222',
          result: 'failure',
          startedAt: at(-7200),
          seconds: 40,
        },
      ],
      active: [
        {
          workflows: ['ci', 'lint'],
          commit: '4444444',
          state: 'running',
          startedAt: at(-83),
          jobsTotal: 2,
          jobsDone: 1,
          jobs: [
            {
              name: 'build',
              state: 'success',
              startedAt: at(-80),
              step: null,
              stepsDone: null,
              stepsTotal: null,
            },
            {
              name: 'test',
              state: 'running',
              startedAt: at(-40),
              step: 'Run suite',
              stepsDone: 2,
              stepsTotal: 5,
            },
          ],
        },
      ],
    },
    deploy: null,
  };
  const site: Pipeline = {
    alias: 'site',
    node: 'edge',
    status: 'available',
    observedAt: generatedAt,
    state: 'running',
    ci: {
      ...ci,
      runs: null,
      failed: null,
      cancelled: null,
      successRate: null,
      recent: [
        { workflows: null, commit: null, result: 'success', startedAt: at(-1800), seconds: 95 },
      ],
      active: [
        {
          workflows: null,
          commit: null,
          state: 'running',
          startedAt: at(-20),
          jobsTotal: 3,
          jobsDone: 1,
          jobs: null,
        },
      ],
    },
    deploy: null,
  };
  return { schemaVersion: 1, publishedAt: generatedAt, generatedAt, pipelines: [pulse, site] };
}

function idle(generatedAt: string): Pipelines {
  const snapshot = running(generatedAt);
  return {
    ...snapshot,
    pipelines: snapshot.pipelines.map((pipeline) => ({
      ...pipeline,
      state: 'idle' as const,
      ci: pipeline.ci && { ...pipeline.ci, active: [] },
    })),
  };
}

describe('Pipelines page', () => {
  let overview: FakeOverview;
  let http: HttpTestingController;
  let fixture: ComponentFixture<PipelinesPage>;

  const text = () => (fixture.nativeElement as HTMLElement).textContent ?? '';
  const card = (alias: string) =>
    Array.from((fixture.nativeElement as HTMLElement).querySelectorAll('article')).find((item) =>
      item.querySelector('h2')?.textContent?.includes(alias),
    )?.textContent ?? '';

  beforeEach(() => {
    vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'performance'] });
    overview = new FakeOverview();
    TestBed.configureTestingModule({
      imports: [PipelinesPage],
      providers: [
        provideHttpClient(),
        provideHttpClientTesting(),
        { provide: OverviewStore, useValue: overview },
      ],
    });
    http = TestBed.inject(HttpTestingController);
    fixture = TestBed.createComponent(PipelinesPage);
    fixture.detectChanges();
    TestBed.tick();
  });

  afterEach(() => {
    fixture.destroy();
    TestBed.resetTestingModule();
    vi.useRealTimers();
  });

  function answer(snapshot: Pipelines): void {
    http.expectOne(url).flush(snapshot);
    fixture.detectChanges();
  }

  it('shows what is running, with a clock that moves every second', () => {
    expect(text()).toContain('Loading pipelines');
    answer(running(at(0)));

    expect(card('pulse')).toContain('Running');
    expect(card('pulse')).toContain('1:23');
    expect(card('pulse')).toContain('1 of 2 jobs finished');
    expect(card('pulse')).toContain('Run suite · step 3 of 5');
    expect(card('pulse')).toContain('4444444');
    expect(card('pulse')).toContain('ci + lint'); // a push that runs two workflows is one run
    const finished = Array.from(
      (fixture.nativeElement as HTMLElement).querySelectorAll('article'),
    ).find((item) => item.querySelector('h2')?.textContent?.includes('pulse'));
    expect(
      Array.from(finished?.querySelectorAll('td[data-label="Workflow"]') ?? []).map((cell) =>
        cell.textContent?.trim(),
      ),
    ).toEqual(['ci', 'ci']); // and the finished ones name theirs

    vi.advanceTimersByTime(5000);
    fixture.detectChanges();
    expect(card('pulse')).toContain('1:28');
    expect(card('pulse')).not.toContain('1:23');
  });

  it('keeps to itself what a repository that publishes only releases does not publish', () => {
    answer(running(at(0)));
    const site = card('site');
    expect(site).toContain('Running');
    expect(site).toContain('1 of 3 jobs finished');
    expect(site).toContain('Successful runs');
    for (const hidden of ['Failed', 'Failing', 'Success rate', 'Workflow', 'Commit', '4444444']) {
      expect(site).not.toContain(hidden);
    }
    expect(site).not.toMatch(/\bci\b/);
  });

  it('takes what is pushed, and does not go back to an older answer that arrives after it', () => {
    answer(running(at(0)));
    overview.handler?.(idle(at(10)));
    fixture.detectChanges();
    expect(card('pulse')).toContain('Passing');
    expect(card('pulse')).not.toContain('Running');
    expect(card('site')).toContain('Idle');

    // The next look at the receiver was asked before the push and answers after it.
    vi.advanceTimersByTime(15_000);
    http.expectOne(url).flush(running(at(5)));
    fixture.detectChanges();
    expect(card('pulse')).toContain('Passing');
  });

  it('stops showing a run that nothing has confirmed for a minute and a half', () => {
    answer(running(at(0)));
    expect(card('pulse')).toContain('Running');

    for (let second = 0; second < 100; second += 5) {
      vi.advanceTimersByTime(5000);
      for (const request of http.match(url))
        request.flush('', { status: 503, statusText: 'Unavailable' });
    }
    fixture.detectChanges();
    expect(card('pulse')).toContain('Ghosted us');
    expect(card('pulse')).not.toContain('Running');
    expect(card('pulse')).not.toContain('1 of 2 jobs finished');
    expect(card('pulse')).toContain('Success rate');
    expect(text()).toContain('Connection interrupted');
  });

  it('says so when the first answer does not come', () => {
    http.expectOne(url).flush('', { status: 503, statusText: 'Unavailable' });
    fixture.detectChanges();
    expect(text()).toContain('temporarily unavailable');
    expect(text()).toContain('Retry');
  });

  it('asks again when the connection comes back', () => {
    answer(running(at(0)));
    overview.live.set(true);
    TestBed.tick();
    http.expectOne(url).flush(idle(at(30)));
    fixture.detectChanges();
    expect(card('pulse')).toContain('Passing');
  });
});
