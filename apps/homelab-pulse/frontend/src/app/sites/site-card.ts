import { ChangeDetectionStrategy, Component, computed, inject, input } from '@angular/core';
import { RouterLink } from '@angular/router';
import { bytes } from '../pulse/readings';
import { Fresh } from './fresh';
import { SiteGlyph } from './site-glyph';
import { Site } from './sites-contracts';
import {
  causeText,
  dayState,
  formatAgo,
  formatSpan,
  milliseconds,
  uptimeSpan,
  uptimeText,
} from './sites';
import { SitesStore } from './sites-store';
import { SparkLine, recentPoints } from './spark-line';
import { count, visitTotal } from './visits';

/** One site on the list of them all; the whole card leads to its page. */
@Component({
  selector: 'app-site-card',
  imports: [Fresh, RouterLink, SiteGlyph, SparkLine],
  host: {
    class: 'panel',
    role: 'article',
    '[class.private]': "site().access === 'private'",
    '[class.down]': "site().state === 'down'",
  },
  templateUrl: './site-card.html',
  styleUrl: './site-card.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class SiteCard {
  private readonly store = inject(SitesStore);
  readonly site = input.required<Site>();

  protected readonly points = computed(() => recentPoints(this.site().recent));
  protected readonly days = computed(() => this.site().days.map(dayState));
  protected readonly uptime = computed(() => uptimeText(this.site().uptime));
  protected readonly counted = computed(() =>
    uptimeSpan(this.site(), this.store.snapshot()?.generatedAt ?? ''),
  );
  /** Whether the card has to say something in words where the answer time would stand. */
  protected readonly told = computed(
    () => this.site().state !== 'up' || this.site().lastCheck?.milliseconds == null,
  );
  /** Only what is known: a fact without a reading is left out. Who comes says more than the outages. */
  protected readonly facts = computed(() => {
    const { state, since, memory, runningSince, traffic } = this.site();
    return [
      traffic
        ? { label: 'Visits in 24 h', value: count(visitTotal(traffic.lastDay)) }
        : { label: 'No outage for', value: state === 'up' && since ? this.span(since) : null },
      { label: 'Memory', value: memory ? bytes(memory.usedBytes) : null },
      { label: 'Running for', value: runningSince ? this.span(runningSince) : null },
    ].filter((fact) => fact.value !== null);
  });

  protected readonly ms = milliseconds;
  protected readonly cause = causeText;

  protected number(value: number): string {
    return milliseconds(value).split(' ')[0];
  }

  protected unit(value: number): string {
    return milliseconds(value).split(' ')[1] ?? '';
  }

  protected span(since: string | null): string {
    return formatSpan(this.store.elapsed(since));
  }

  protected ago(at: string): string {
    return formatAgo(this.store.elapsed(at));
  }
}
