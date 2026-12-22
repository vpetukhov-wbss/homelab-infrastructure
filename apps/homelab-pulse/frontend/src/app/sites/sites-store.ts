import { HttpClient } from '@angular/common/http';
import { DestroyRef, Injectable, computed, effect, inject, signal, untracked } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { finalize } from 'rxjs';
import { OverviewStore } from '../pulse/overview-store';
import { elapsedSeconds } from '../pulse/pipelines';
import { SecuritySnapshot, Sites } from './sites-contracts';
import { HOLD_LIMIT_MS, newerSites, sitesNow, validSecurity, validSites } from './sites';

interface Held {
  snapshot: Sites;
  /** When it arrived, on the browser's monotonic clock: the browser's date shows in no age. */
  receivedAt: number;
}

/**
 * What the Sites pages show, one for the row on top and the page under it. It listens on the
 * connection the header already holds, so a check is on the page as soon as the receiver has it,
 * and asks again every 15 seconds in case a push was missed.
 */
@Injectable()
export class SitesStore {
  private readonly http = inject(HttpClient);
  private readonly overview = inject(OverviewStore);
  private readonly lifetime = inject(DestroyRef);
  private readonly held = signal<Held | undefined>(undefined);
  private readonly failure = signal(false);
  private readonly clock = signal(performance.now());
  private readonly security = signal<SecuritySnapshot | undefined>(undefined);
  private fetching = false;
  private refreshQueued = false;

  readonly snapshot = computed(() => this.held()?.snapshot);
  readonly unavailable = this.failure.asReadonly();
  readonly live = computed(() => this.overview.status() === 'Live');
  /** Nothing has been heard for so long that the last answer no longer says how things are. */
  readonly stale = computed(() => {
    const held = this.held();
    return !!held && this.clock() - held.receivedAt > HOLD_LIMIT_MS;
  });
  readonly sites = computed(() => sitesNow(this.snapshot()?.sites ?? [], this.stale()));
  /** fail2ban's own bans of the last 6 hours, by jail and country, never the address. */
  readonly bans = computed(() => this.security()?.recent ?? []);
  readonly securityHome = computed(() => this.security()?.home ?? null);

  constructor() {
    const stop = this.overview.listen<Sites>('SitesUpdated', (snapshot) => {
      // A connection keeps the view it was opened with. When the reader has come in through WireGuard
      // since, or left it, the answers say so first, and the two views must not take turns.
      const owner = this.snapshot()?.owner;
      if (owner === undefined || owner === snapshot?.owner) this.apply(snapshot);
    });
    const stopSecurity = this.overview.listen<SecuritySnapshot>('SecurityUpdated', (snapshot) => {
      if (validSecurity(snapshot)) this.security.set(snapshot);
    });
    const polling = setInterval(() => {
      this.refresh();
      this.refreshSecurity();
    }, 15_000);
    const ticking = setInterval(() => this.clock.set(performance.now()), 1000);
    this.lifetime.onDestroy(() => {
      stop();
      stopSecurity();
      clearInterval(polling);
      clearInterval(ticking);
    });
    // The first look, and one more whenever the connection comes back: what was pushed meanwhile is lost.
    effect(() => {
      if (this.live() || !this.held()) {
        untracked(() => {
          this.refresh();
          this.refreshSecurity();
        });
      }
    });
  }

  private refreshSecurity(): void {
    if (this.lifetime.destroyed) return;
    this.http
      .get<SecuritySnapshot>('/api/v1/security.json', { cache: 'no-store' })
      .pipe(takeUntilDestroyed(this.lifetime))
      .subscribe((snapshot) => {
        if (validSecurity(snapshot)) this.security.set(snapshot);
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
      .get<Sites>('/api/v1/sites.json', { cache: 'no-store' })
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

  /** How long the browser has held the last answer, in ms. It moves every second. */
  readonly heldMilliseconds = computed(() => {
    const held = this.held();
    return held ? Math.max(0, this.clock() - held.receivedAt) : 0;
  });

  /** The same, to the millisecond: for what is drawn many times a second. */
  heldNow(): number {
    const held = untracked(this.held);
    return held ? performance.now() - held.receivedAt : 0;
  }

  /** Seconds since `at`, as of this moment and by the receiver's clock. */
  elapsed(at: string | null | undefined): number | null {
    const held = this.held();
    return held ? elapsedSeconds(at, held.snapshot.generatedAt, this.heldMilliseconds()) : null;
  }

  private apply(snapshot: Sites): void {
    if (!validSites(snapshot)) {
      this.failure.set(true);
      return;
    }
    this.failure.set(false);
    const current = this.held()?.snapshot;
    const next = newerSites(current, snapshot);
    if (next && next !== current) {
      const now = performance.now();
      this.held.set({ snapshot: next, receivedAt: now });
      this.clock.set(now);
    }
  }
}
