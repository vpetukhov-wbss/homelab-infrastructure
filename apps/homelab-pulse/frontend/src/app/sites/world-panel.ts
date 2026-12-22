import {
  ChangeDetectionStrategy,
  Component,
  DestroyRef,
  computed,
  effect,
  inject,
  input,
  signal,
  untracked,
} from '@angular/core';
import { isStill } from './fresh';
import { MAP_HEIGHT, MAP_WIDTH, countryName, countryPoint, distanceKm, landPath } from './geo';
import { SiteRequest, SiteVisits } from './sites-contracts';
import { arcPath, count, countedSpan, worldMarks } from './visits';

/** So many countries are listed beside the map; the table has all of them. */
const LISTED = 6;
/** How long an arc takes to cross the map and fade. */
const ARC_MS = 3200;
/** More arcs at once would be a tangle. */
const ARCS = 6;

/**
 * The countries people came from in the last week, by the country each address is registered to,
 * and an arc for each visit as it comes.
 */
@Component({
  selector: 'app-world-panel',
  host: { class: 'panel' },
  templateUrl: './world-panel.html',
  styleUrl: './world-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class WorldPanel {
  readonly visits = input.required<SiteVisits>();
  /** The requests of the last minutes; null while they are not counted. */
  readonly recent = input.required<readonly SiteRequest[] | null>();
  readonly generatedAt = input.required<string>();

  protected readonly width = MAP_WIDTH;
  protected readonly height = MAP_HEIGHT;
  protected readonly land = landPath();
  protected readonly count = count;
  protected readonly marks = computed(() => worldMarks(this.visits().countries));
  protected readonly home = computed(() => {
    const home = this.visits().home;
    return home ? countryPoint(home) : null;
  });
  protected readonly span = computed(() =>
    countedSpan(this.visits().countingSince, this.generatedAt(), 7),
  );
  protected readonly people = computed(() =>
    this.visits().countries.reduce((sum, item) => sum + item.people, 0),
  );
  protected readonly listed = computed(() => {
    const countries = this.visits().countries;
    const most = Math.max(1, ...countries.map((item) => item.people));
    return countries.slice(0, LISTED).map((item) => ({
      ...item,
      name: countryName(item.country),
      share: (100 * item.people) / most,
    }));
  });
  protected readonly all = computed(() =>
    this.visits().countries.map((item) => ({ ...item, name: countryName(item.country) })),
  );
  protected readonly words = computed(() => {
    const listed = this.listed();
    if (!listed.length) return 'A map of the world without visits yet.';
    const places =
      listed.length === 1 ? 'one country' : `${this.visits().countries.length} countries`;
    return `A map of the visits by people from ${places}; most came from ${listed[0].name}.`;
  });

  protected readonly hovered = signal<string | null>(null);
  protected readonly tip = computed(() => {
    const mark = this.marks().find((item) => item.country === this.hovered());
    if (!mark) return null;
    const home = this.visits().home;
    const km = home && mark.country !== home ? distanceKm(home, mark.country) : null;
    return {
      ...mark,
      away:
        mark.country === home
          ? 'home'
          : km === null
            ? null
            : `${count(Math.round(km / 10) * 10)} km`,
      left: (100 * mark.x) / MAP_WIDTH,
      top: (100 * mark.y) / MAP_HEIGHT,
    };
  });

  /** The visits as they come, each an arc from its country to the lab, gone after a few seconds. */
  protected readonly arcs = signal<{ id: number; path: string }[]>([]);
  /** The table is made only for whoever opens it. */
  protected readonly table = signal(false);
  private seen: number | undefined;
  private next = 0;

  constructor() {
    const timers = new Set<ReturnType<typeof setTimeout>>();
    inject(DestroyRef).onDestroy(() => timers.forEach(clearTimeout));
    effect(() => {
      const recent = this.recent();
      const home = this.visits().home;
      untracked(() => {
        if (!recent) return;
        const newest = Math.max(-Infinity, ...recent.map((item) => Date.parse(item.at)));
        // What was there when the count was first seen is not coming now.
        const before = this.seen ?? newest;
        this.seen = Math.max(before, newest);
        if (!home || isStill()) return;
        const fresh = recent
          // The map is of where people come from: an arc for each new visit of a person, not each request.
          .filter(
            (item) =>
              item.visit && item.from === 'person' && item.country && Date.parse(item.at) > before,
          )
          .flatMap((item) => {
            const path = arcPath(item.country!, home);
            return path ? [{ id: this.next++, path }] : [];
          });
        if (!fresh.length) return;
        this.arcs.update((arcs) => [...arcs, ...fresh].slice(-ARCS));
        const timer = setTimeout(() => {
          timers.delete(timer);
          const gone = new Set(fresh.map((arc) => arc.id));
          this.arcs.update((arcs) => arcs.filter((arc) => !gone.has(arc.id)));
        }, ARC_MS);
        timers.add(timer);
      });
    });
  }

  /** The country nearest to the pointer, within reach. */
  protected point(event: PointerEvent): void {
    const box = (event.currentTarget as HTMLElement).getBoundingClientRect();
    if (!box.width) return;
    const x = ((event.clientX - box.left) / box.width) * MAP_WIDTH;
    const y = ((event.clientY - box.top) / box.height) * MAP_HEIGHT;
    let best: string | null = null;
    let distance = 9;
    for (const mark of this.marks()) {
      const away = Math.hypot(mark.x - x, mark.y - y) - mark.radius;
      if (away < distance) {
        distance = away;
        best = mark.country;
      }
    }
    this.hovered.set(best);
  }
}
