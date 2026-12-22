import {
  ChangeDetectionStrategy,
  Component,
  ElementRef,
  computed,
  input,
  signal,
  viewChild,
} from '@angular/core';
import { SiteVisits } from './sites-contracts';
import { WEEKDAYS, WeekHour, count, countedSpan, weekHours } from './visits';

/** People's visits by weekday and hour of the reader's own time, over the last four weeks. */
@Component({
  selector: 'app-week-panel',
  host: { class: 'panel', '(document:pointerdown)': 'dismiss($event)' },
  templateUrl: './week-panel.html',
  styleUrl: './week-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class WeekPanel {
  private readonly plot = viewChild.required<ElementRef<HTMLElement>>('plot');
  readonly visits = input.required<SiteVisits>();
  readonly generatedAt = input.required<string>();

  protected readonly days = WEEKDAYS;
  protected readonly hours = Array.from({ length: 24 }, (_, hour) => hour);
  protected readonly count = count;
  protected readonly week = computed(() => weekHours(this.visits()));
  private readonly most = computed(() =>
    Math.max(0, ...this.week().flatMap((day) => day.map((hour) => hour.visits ?? 0))),
  );
  protected readonly span = computed(() =>
    countedSpan(this.visits().countingSince, this.generatedAt(), 28, 'Last 4 weeks'),
  );
  /** The hour the reader is in now, by the receiver's clock. */
  protected readonly now = computed(() => {
    const at = new Date(this.generatedAt());
    return { day: (at.getDay() + 6) % 7, hour: at.getHours() };
  });
  /** Whether some hours were not counted. */
  protected readonly gaps = computed(() =>
    this.week().some((day) => day.some((hour) => hour.visits === null)),
  );
  /** The rows are made only for whoever opens them. */
  protected readonly table = signal(false);
  protected readonly hovered = signal<{ day: number; hour: number } | null>(null);
  protected readonly picked = computed(() => {
    const at = this.hovered();
    return at && { ...at, ...this.week()[at.day][at.hour] };
  });
  /** The same in words: what is inside a picture is not read out. */
  protected readonly said = computed(() => {
    const at = this.picked();
    if (!at) return '';
    const what =
      at.visits === null
        ? 'not counted'
        : `${count(at.visits)} ${at.visits === 1 ? 'visit' : 'visits'} in ${this.weeks(at.weeks)}`;
    return `${this.slot(at.day, at.hour)}: ${what}`;
  });
  protected readonly words = computed(() => {
    let busiest: { day: number; hour: number; visits: number } | null = null;
    this.week().forEach((day, index) =>
      day.forEach((hour, at) => {
        if (hour.visits && (!busiest || hour.visits > busiest.visits)) {
          busiest = { day: index, hour: at, visits: hour.visits };
        }
      }),
    );
    const most = busiest as { day: number; hour: number } | null;
    const top = most ? ` The busiest is ${this.slot(most.day, most.hour)}.` : ' None yet.';
    return `People’s visits by weekday and hour.${top} The arrow keys go through the hours.`;
  });

  /** How bright an hour is drawn: by its share of the busiest, so that a single visit still shows. */
  protected bright(hour: WeekHour): number | null {
    const most = this.most();
    return hour.visits && most ? 0.12 + (0.88 * hour.visits) / most : null;
  }

  protected slot(day: number, hour: number): string {
    return `${WEEKDAYS[day]} ${String(hour).padStart(2, '0')}:00`;
  }

  protected weeks(weeks: number): string {
    return weeks === 1 ? 'one week' : `${weeks} weeks`;
  }

  protected point(event: PointerEvent): void {
    const box = this.plot().nativeElement.getBoundingClientRect();
    if (!box.width || !box.height) return;
    const hour = Math.floor(((event.clientX - box.left) / box.width) * 24);
    const day = Math.floor(((event.clientY - box.top) / box.height) * 7);
    this.hovered.set({ day: Math.min(6, Math.max(0, day)), hour: Math.min(23, Math.max(0, hour)) });
  }

  // A tap keeps its tooltip until a press elsewhere; a mouse takes it along.
  protected leave(event: PointerEvent): void {
    if (event.pointerType === 'mouse') this.hovered.set(null);
  }

  protected dismiss(event: Event): void {
    if (!this.plot().nativeElement.contains(event.target as Node | null)) this.hovered.set(null);
  }

  /** Left and right go through the hours of a day, up and down through the days. */
  protected step(event: KeyboardEvent): void {
    const move = { ArrowLeft: [0, -1], ArrowRight: [0, 1], ArrowUp: [-1, 0], ArrowDown: [1, 0] }[
      event.key
    ];
    if (!move) return;
    event.preventDefault();
    const at = this.hovered();
    if (!at) {
      this.hovered.set(this.now());
      return;
    }
    this.hovered.set({
      day: Math.min(6, Math.max(0, at.day + move[0])),
      hour: Math.min(23, Math.max(0, at.hour + move[1])),
    });
  }
}
