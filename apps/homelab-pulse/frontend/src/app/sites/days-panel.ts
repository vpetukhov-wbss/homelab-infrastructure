import {
  ChangeDetectionStrategy,
  Component,
  ElementRef,
  computed,
  inject,
  input,
  signal,
  viewChild,
} from '@angular/core';
import { DayState, causeText, dayState, formatSpan, moment, uptimeText, utcDay } from './sites';
import { SiteDetail, SiteOutage } from './sites-contracts';
import { SitesStore } from './sites-store';

/** The days a site was up, down or not looked at, and its outages one by one. */
@Component({
  selector: 'app-days-panel',
  host: { class: 'panel', '(document:pointerdown)': 'dismiss($event)' },
  templateUrl: './days-panel.html',
  styleUrl: './days-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class DaysPanel {
  private readonly store = inject(SitesStore);
  private readonly plot = viewChild.required<ElementRef<HTMLElement>>('plot');
  readonly days = input.required<SiteDetail['days']>();
  readonly outages = input.required<readonly SiteOutage[]>();
  readonly countingSince = input.required<string | null>();

  protected readonly kinds: readonly { state: DayState; name: string }[] = [
    { state: 'full', name: 'All answered' },
    { state: 'part', name: 'Some failed' },
    { state: 'down', name: 'All failed' },
    { state: 'none', name: 'No checks' },
  ];
  protected readonly bars = computed(() =>
    this.days().map((day) => ({
      ...day,
      state: dayState(day.checks > 0 ? (100 * day.answered) / day.checks : null),
      uptime: uptimeText(day),
    })),
  );
  protected readonly hovered = signal<number | null>(null);
  protected readonly picked = computed(() => {
    const index = this.hovered();
    const bar = index === null ? undefined : this.bars()[index];
    return bar && index !== null ? { bar, left: (100 * (index + 0.5)) / this.bars().length } : null;
  });
  /** The same in words: what is inside a picture is not read out. */
  protected readonly said = computed(() => {
    const bar = this.picked()?.bar;
    if (!bar) return '';
    return bar.uptime
      ? `${utcDay(bar.day)}: ${bar.uptime} up, ${bar.answered} of ${bar.checks} checks answered`
      : `${utcDay(bar.day)}: no checks`;
  });
  protected readonly words = computed(() => {
    const checked = this.bars().filter((bar) => bar.state !== 'none');
    const failed = checked.filter((bar) => bar.state !== 'full').length;
    return `The last ${this.days().length} days: ${checked.length} with checks, ${failed} of them with a check that failed. The arrow keys go through the days.`;
  });

  protected readonly cause = causeText;
  protected readonly moment = moment;
  protected readonly day = utcDay;

  protected lasted(outage: SiteOutage): string {
    if (!outage.endedAt) return formatSpan(this.store.elapsed(outage.startedAt));
    return formatSpan((Date.parse(outage.endedAt) - Date.parse(outage.startedAt)) / 1000);
  }

  protected point(event: PointerEvent): void {
    const box = this.plot().nativeElement.getBoundingClientRect();
    const count = this.bars().length;
    const index = Math.floor(((event.clientX - box.left) / box.width) * count);
    this.hovered.set(Math.min(count - 1, Math.max(0, index)));
  }

  // A tap keeps its tooltip until a press elsewhere; a mouse takes it along.
  protected leave(event: PointerEvent): void {
    if (event.pointerType === 'mouse') this.hovered.set(null);
  }

  protected dismiss(event: Event): void {
    if (!this.plot().nativeElement.contains(event.target as Node | null)) this.hovered.set(null);
  }

  protected step(by: number, event: Event): void {
    event.preventDefault();
    const count = this.bars().length;
    this.hovered.set(Math.min(count - 1, Math.max(0, (this.hovered() ?? count) + by)));
  }
}
