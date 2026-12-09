import { HttpClient } from '@angular/common/http';
import { DestroyRef, Injectable, computed, effect, inject, signal, untracked } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { finalize } from 'rxjs';
import { Pipeline, Pipelines } from './contracts';
import { OverviewStore } from './overview-store';
import { elapsedSeconds, newerPipelines, validPipelines } from './pipelines';

/** What the browser holds without hearing from the receiver is no longer a live reading. */
const HOLD_LIMIT_MS = 90_000;

interface Held {
  snapshot: Pipelines;
  /** When it arrived, on the browser's monotonic clock: the page's own time never shows in a run's age. */
  receivedAt: number;
}

/**
 * The pipelines page's data. It listens on the connection the header already holds, so a change
 * is on the page as soon as the receiver has it, and asks again every 15 seconds in case a push
 * was missed. The second-by-second clock of a running pipeline is computed here from the time of
 * the last answer, never from the browser's idea of the date.
 */
@Injectable()
export class PipelinesStore {
  private readonly http = inject(HttpClient);
  private readonly overview = inject(OverviewStore);
  private readonly lifetime = inject(DestroyRef);
  private readonly held = signal<Held | undefined>(undefined);
  private readonly failure = signal(false);
  private readonly clock = signal(performance.now());
  private fetching = false;
  private refreshQueued = false;

  readonly snapshot = computed(() => this.held()?.snapshot);
  readonly unavailable = this.failure.asReadonly();
  readonly live = computed(() => this.overview.status() === 'Live');
  /** The pipelines as they are now: those not heard of for a while keep their numbers and lose what is going on. */
  readonly pipelines = computed<Pipeline[]>(() => {
    const held = this.held();
    if (!held) return [];
    if (this.clock() - held.receivedAt <= HOLD_LIMIT_MS) return held.snapshot.pipelines;
    return held.snapshot.pipelines.map((pipeline) => ({
      ...pipeline,
      status: 'stale' as const,
      state: null,
      ci: pipeline.ci && { ...pipeline.ci, active: [] },
      deploy: pipeline.deploy && { ...pipeline.deploy, state: null, attemptAt: null },
    }));
  });

  constructor() {
    const stop = this.overview.listen<Pipelines>('PipelinesUpdated', (snapshot) =>
      this.apply(snapshot),
    );
    const polling = setInterval(() => this.refresh(), 15_000);
    const ticking = setInterval(() => this.clock.set(performance.now()), 1000);
    this.lifetime.onDestroy(() => {
      stop();
      clearInterval(polling);
      clearInterval(ticking);
    });
    // The first look, and one more whenever the connection comes back: what was pushed meanwhile is lost.
    effect(() => {
      if (this.live() || !this.held()) untracked(() => this.refresh());
    });
  }

  refresh(): void {
    if (this.lifetime.destroyed) return;
    if (this.fetching) {
      this.refreshQueued = true;
      return;
    }
    this.fetching = true;
    this.http
      .get<Pipelines>('/api/v1/pipelines.json', { cache: 'no-store' })
      .pipe(
        takeUntilDestroyed(this.lifetime),
        finalize(() => {
          this.fetching = false;
          if (this.refreshQueued) {
            this.refreshQueued = false;
            this.refresh();
          }
        }),
      )
      .subscribe({
        next: (snapshot) => this.apply(snapshot),
        error: () => this.failure.set(true),
      });
  }

  /** Seconds since `startedAt`, as of this moment: it moves every second. */
  elapsed(startedAt: string | null | undefined): number | null {
    const held = this.held();
    if (!held) return null;
    return elapsedSeconds(startedAt, held.snapshot.generatedAt, this.clock() - held.receivedAt);
  }

  private apply(snapshot: Pipelines): void {
    if (!validPipelines(snapshot)) {
      this.failure.set(true);
      return;
    }
    this.failure.set(false);
    const current = this.held()?.snapshot;
    const next = newerPipelines(current, snapshot);
    if (next && next !== current) this.held.set({ snapshot: next, receivedAt: performance.now() });
  }
}
