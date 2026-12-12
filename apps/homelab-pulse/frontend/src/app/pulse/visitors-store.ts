import { HttpClient } from '@angular/common/http';
import { DestroyRef, Injectable, inject, signal } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { finalize } from 'rxjs';
import { Visitors } from './contracts';
import { browserStorage, isOwnerBrowser, validVisitors } from './visitors';

const REFRESH_MS = 60_000;

/**
 * Reports this page load once, then reads the visitor counts: right after the report, so the
 * numbers include it, and once a minute after that. A failed read keeps the last numbers.
 */
@Injectable({ providedIn: 'root' })
export class VisitorsStore {
  private readonly http = inject(HttpClient);
  private readonly lifetime = inject(DestroyRef);
  private readonly current = signal<Visitors | undefined>(undefined);
  private readonly failure = signal(false);
  private fetching = false;

  readonly snapshot = this.current.asReadonly();
  readonly unavailable = this.failure.asReadonly();

  constructor() {
    this.http
      .post('/api/v1/visits', { owner: isOwnerBrowser(browserStorage()) })
      .pipe(
        takeUntilDestroyed(this.lifetime),
        finalize(() => this.refresh()),
      )
      .subscribe({ error: () => undefined });
    const polling = setInterval(() => this.refresh(), REFRESH_MS);
    this.lifetime.onDestroy(() => clearInterval(polling));
  }

  refresh(): void {
    if (this.lifetime.destroyed || this.fetching) return;
    this.fetching = true;
    this.http
      .get<unknown>('/api/v1/visitors.json', { cache: 'no-store' })
      .pipe(
        takeUntilDestroyed(this.lifetime),
        finalize(() => (this.fetching = false)),
      )
      .subscribe({
        next: (snapshot) => {
          if (validVisitors(snapshot)) {
            this.current.set(snapshot);
            this.failure.set(false);
          } else {
            this.failure.set(true);
          }
        },
        error: () => this.failure.set(true),
      });
  }
}
