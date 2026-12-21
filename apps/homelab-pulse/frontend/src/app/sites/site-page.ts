import {
  ChangeDetectionStrategy,
  Component,
  computed,
  effect,
  inject,
  signal,
} from '@angular/core';
import { toSignal } from '@angular/core/rxjs-interop';
import { formatDate } from '@angular/common';
import { Title } from '@angular/platform-browser';
import { ActivatedRoute, RouterLink } from '@angular/router';
import { ContainersPanel } from './containers-panel';
import { DaysPanel } from './days-panel';
import { Fresh } from './fresh';
import { PathPanel } from './path-panel';
import { ResponsePanel } from './response-panel';
import { SiteGlyph } from './site-glyph';
import { historyKeeps, siteReading, validDetail, validHistory } from './site-readings';
import {
  certificateDays,
  certificateText,
  formatAgo,
  formatSpan,
  milliseconds,
  moment,
  stateText,
  uptimeSpan,
  uptimeText,
} from './sites';
import { SiteDetail, SiteHistory, SiteRecord, SiteWindow } from './sites-contracts';
import { SitesStore } from './sites-store';

/** Everything that is measured about one site. */
@Component({
  selector: 'app-site-page',
  imports: [ContainersPanel, DaysPanel, Fresh, PathPanel, ResponsePanel, RouterLink, SiteGlyph],
  templateUrl: './site-page.html',
  styleUrl: './site-page.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class SitePage {
  protected readonly store = inject(SitesStore);
  private readonly params = toSignal(inject(ActivatedRoute).paramMap, { requireSync: true });
  private readonly alias = computed(() => this.params().get('alias') ?? '');
  protected readonly site = computed(() =>
    this.store.sites().find((site) => site.alias === this.alias()),
  );
  protected readonly window = signal<SiteWindow>('1h');

  /** Only a site on the list is asked about. */
  private readonly address = computed(() =>
    this.site() ? `/api/v1/sites/${encodeURIComponent(this.alias())}` : undefined,
  );
  private readonly check = computed(() => this.site()?.lastCheck?.at);
  protected readonly detail = siteReading<SiteDetail>({
    url: () => this.address() && `${this.address()}.json`,
    check: this.check,
    snapshot: this.store.snapshot,
    keeps: () => 0,
    valid: (detail) => validDetail(detail, this.alias()),
  });
  protected readonly history = siteReading<SiteHistory>({
    url: () => this.address() && `${this.address()}/${this.window()}.json`,
    check: this.check,
    snapshot: this.store.snapshot,
    keeps: () => historyKeeps[this.window()],
    valid: (history) => validHistory(history, this.alias(), this.window()),
  });

  protected readonly everySeconds = computed(() => this.store.snapshot()?.everySeconds);
  protected readonly uptime = computed(() => {
    const site = this.site();
    return site ? uptimeText(site.uptime) : null;
  });
  protected readonly counted = computed(() => {
    const site = this.site();
    return site ? uptimeSpan(site, this.store.snapshot()?.generatedAt ?? '') : '';
  });
  protected readonly certificate = computed(() => {
    const at = this.site()?.certificateExpiresAt ?? null;
    const generatedAt = this.store.snapshot()?.generatedAt ?? '';
    const days = certificateDays(at, generatedAt, this.store.heldMilliseconds());
    return at === null || days === null ? null : { at, days, text: certificateText(days) };
  });
  /** Only what has been measured; a record without a value is left out. */
  protected readonly records = computed(() => {
    const records = this.detail.value()?.records;
    if (!records) return [];
    const { fastest, slowest, longestRun, countingSince } = records;
    const answer = (record: SiteRecord | null) =>
      record && { value: milliseconds(record.milliseconds), when: moment(record.at) };
    const run = longestRun && {
      value: longestRun.endedAt
        ? formatSpan((Date.parse(longestRun.endedAt) - Date.parse(longestRun.startedAt)) / 1000)
        : formatSpan(this.store.elapsed(longestRun.startedAt)),
      when: longestRun.endedAt ? `until ${moment(longestRun.endedAt)}` : 'and still going',
    };
    return [
      { name: 'Fastest answer', ...answer(fastest) },
      { name: 'Slowest answer', ...answer(slowest) },
      { name: 'Longest run without an outage', ...run },
      {
        name: 'Counting since',
        ...(countingSince && { value: moment(countingSince), when: undefined }),
      },
    ].filter((record) => record.value !== undefined);
  });

  protected readonly ms = milliseconds;
  protected readonly stateText = stateText;

  constructor() {
    const title = inject(Title);
    effect(() => {
      const name = this.site()?.name;
      if (name) title.setTitle(`${name} · HomeLab Pulse`);
    });
  }

  protected ago(at: string): string {
    return formatAgo(this.store.elapsed(at));
  }

  protected installed(at: string): string {
    return formatDate(at, 'd MMM', 'en-US');
  }
}
