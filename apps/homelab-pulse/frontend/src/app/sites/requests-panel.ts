import { formatDate } from '@angular/common';
import {
  ChangeDetectionStrategy,
  Component,
  ElementRef,
  computed,
  input,
  signal,
  viewChild,
} from '@angular/core';
import { SiteHistory, SiteRequestCounts, siteResults } from './sites-contracts';
import {
  BAR,
  count,
  requestBars,
  requestTotal,
  resultColour,
  resultWord,
  resultsText,
  windowWords,
} from './visits';

/** What visitors asked for, as bars over the window of the response time: answered at the bottom. */
@Component({
  selector: 'app-requests-panel',
  host: { class: 'panel', '(document:pointerdown)': 'dismiss($event)' },
  templateUrl: './requests-panel.html',
  styleUrl: './requests-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class RequestsPanel {
  private readonly plot = viewChild<ElementRef<HTMLElement>>('plot');
  readonly history = input.required<SiteHistory | undefined>();
  readonly failed = input(false);

  protected readonly bar = BAR;
  protected readonly results = siteResults;
  protected readonly colour = resultColour;
  protected readonly word = resultWord;
  protected readonly count = count;
  protected readonly hovered = signal<number | null>(null);
  /** The rows are made only for whoever opens them. */
  protected readonly table = signal(false);

  protected readonly bars = computed(() => {
    const history = this.history();
    return history ? requestBars(history) : null;
  });
  protected readonly span = computed(() => {
    const window = this.history()?.window;
    return window ? windowWords[window] : 'this window';
  });
  protected readonly rows = computed(() =>
    (this.history()?.buckets ?? [])
      .filter((bucket) => bucket.requests)
      .map((bucket) => ({ startedAt: bucket.startedAt, requests: bucket.requests! }))
      .reverse(),
  );
  protected readonly picked = computed(() => {
    const index = this.hovered();
    const buckets = this.history()?.buckets ?? [];
    if (index === null || !buckets[index]) return null;
    const requests = buckets[index].requests;
    return {
      startedAt: buckets[index].startedAt,
      requests,
      total: requests && requestTotal(requests),
      left: (100 * index) / buckets.length,
      width: 100 / buckets.length,
    };
  });
  /** The same in words: what is inside a picture is not read out. */
  protected readonly said = computed(() => {
    const at = this.picked();
    if (!at) return '';
    const what = at.requests ? this.summary(at.requests) : 'not counted';
    return `${this.time(at.startedAt)}: ${what}`;
  });
  protected readonly words = computed(() => {
    const history = this.history();
    if (!history) return '';
    const sum: SiteRequestCounts = { answered: 0, moved: 0, missing: 0, failed: 0 };
    for (const bucket of history.buckets) {
      for (const result of siteResults) sum[result] += bucket.requests?.[result] ?? 0;
    }
    return `Requests, ${history.window}: ${this.summary(sum)}. The arrow keys go through the window.`;
  });

  protected summary(requests: SiteRequestCounts): string {
    const total = requestTotal(requests);
    const all = `${count(total)} ${total === 1 ? 'request' : 'requests'}`;
    return total ? `${all}, ${resultsText(requests)}` : all;
  }

  /** The start of one part of the window, as exact as the part is long. */
  protected time(at: string): string {
    const window = this.history()?.window;
    return formatDate(at, window === '1h' ? 'HH:mm' : 'd MMM, HH:mm', 'en-US');
  }

  protected point(event: PointerEvent): void {
    const box = (event.currentTarget as HTMLElement).getBoundingClientRect();
    const total = this.history()?.buckets.length ?? 0;
    const index = Math.floor(((event.clientX - box.left) / box.width) * total);
    this.hovered.set(Math.min(total - 1, Math.max(0, index)));
  }

  // A tap keeps its tooltip until a press elsewhere; a mouse takes it along.
  protected leave(event: PointerEvent): void {
    if (event.pointerType === 'mouse') this.hovered.set(null);
  }

  protected dismiss(event: Event): void {
    const plot = this.plot()?.nativeElement;
    if (!plot || !plot.contains(event.target as Node | null)) this.hovered.set(null);
  }

  protected step(by: number, event: Event): void {
    event.preventDefault();
    const total = this.history()?.buckets.length ?? 0;
    const current = this.hovered() ?? total;
    this.hovered.set(Math.min(total - 1, Math.max(0, current + by)));
  }
}
