import { formatDate } from '@angular/common';
import {
  ChangeDetectionStrategy,
  Component,
  ElementRef,
  computed,
  input,
  model,
  signal,
  viewChild,
} from '@angular/core';
import { CELL, LEVELS, heatMap, historyTotals } from './heat-map';
import { milliseconds } from './sites';
import { SiteHistory, SiteWindow, siteWindows } from './sites-contracts';

/** How long the answers took, as a map: time from left to right, the steps of speed from the bottom up. */
@Component({
  selector: 'app-response-panel',
  host: { class: 'panel', '(document:pointerdown)': 'dismiss($event)' },
  templateUrl: './response-panel.html',
  styleUrl: './response-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class ResponsePanel {
  private readonly plot = viewChild<ElementRef<HTMLElement>>('plot');
  readonly history = input.required<SiteHistory | undefined>();
  readonly failed = input(false);
  readonly window = model.required<SiteWindow>();

  protected readonly windows = siteWindows;
  protected readonly cell = CELL;
  protected readonly levels = LEVELS;
  protected readonly ms = milliseconds;
  protected readonly hovered = signal<number | null>(null);
  /** The rows are made only for whoever opens them. */
  protected readonly table = signal(false);

  protected readonly map = computed(() => {
    const history = this.history();
    return history ? heatMap(history) : null;
  });
  protected readonly rows = computed(() =>
    (this.history()?.buckets ?? []).filter((bucket) => bucket.checks).reverse(),
  );
  protected readonly picked = computed(() => {
    const index = this.hovered();
    const buckets = this.history()?.buckets ?? [];
    if (index === null || !buckets[index]) return null;
    return {
      bucket: buckets[index],
      left: (100 * index) / buckets.length,
      width: 100 / buckets.length,
    };
  });
  /** The same in words: what is inside a picture is not read out. */
  protected readonly said = computed(() => {
    const bucket = this.picked()?.bucket;
    if (!bucket) return '';
    const facts = [
      bucket.median === null ? '' : `middle answer ${milliseconds(bucket.median)}`,
      bucket.checks ? `${bucket.checks} checks` : 'no checks',
      bucket.failed ? `${bucket.failed} failed` : '',
    ].filter(Boolean);
    return `${this.time(bucket.startedAt)}: ${facts.join(', ')}`;
  });
  protected readonly words = computed(() => {
    const history = this.history();
    if (!history) return '';
    const { checks, failed } = historyTotals(history);
    return `Response time, ${history.window}: ${checks} checks, ${failed} failed. The arrow keys go through the window.`;
  });

  protected choose(window: SiteWindow): void {
    this.window.set(window);
    this.hovered.set(null);
  }

  /** The start of one part of the window, as exact as the part is long. */
  protected time(at: string): string {
    const window = this.history()?.window;
    return formatDate(at, window === '1h' ? 'HH:mm' : 'd MMM, HH:mm', 'en-US');
  }

  protected point(event: PointerEvent): void {
    const box = (event.currentTarget as HTMLElement).getBoundingClientRect();
    const count = this.history()?.buckets.length ?? 0;
    const index = Math.floor(((event.clientX - box.left) / box.width) * count);
    this.hovered.set(Math.min(count - 1, Math.max(0, index)));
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
    const count = this.history()?.buckets.length ?? 0;
    const current = this.hovered() ?? count;
    this.hovered.set(Math.min(count - 1, Math.max(0, current + by)));
  }
}
