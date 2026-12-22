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
import { MAP_HEIGHT, MAP_WIDTH, countryName, countryPoint, landPath } from './geo';
import { SecurityBan } from './sites-contracts';
import { arcPath } from './visits';

/** So many bans are listed under the map. */
const LISTED = 8;
/** How long an arc takes to cross the map and fade. */
const ARC_MS = 3200;
/** More arcs at once would be a tangle. */
const ARCS = 6;

/**
 * fail2ban's own bans of the last 6 hours, as an arc from the banned address's country to the lab,
 * like the one on the visits map but for scans and guessed logins, never the address itself.
 */
@Component({
  selector: 'app-attacks-panel',
  host: { class: 'panel' },
  templateUrl: './attacks-panel.html',
  styleUrl: './attacks-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class AttacksPanel {
  readonly bans = input.required<readonly SecurityBan[]>();
  readonly home = input.required<string | null>();

  protected readonly width = MAP_WIDTH;
  protected readonly height = MAP_HEIGHT;
  protected readonly land = landPath();
  protected readonly homeMark = computed(() => {
    const home = this.home();
    return home ? countryPoint(home) : null;
  });
  protected readonly listed = computed(() =>
    [...this.bans()]
      .sort((a, b) => Date.parse(b.at) - Date.parse(a.at))
      .slice(0, LISTED)
      .map((ban) => ({
        ...ban,
        name: countryName(ban.country),
        time: new Date(ban.at).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }),
      })),
  );
  protected readonly words = computed(() => {
    const n = this.bans().length;
    return n === 0
      ? 'A map with no SSH bans in the last 6 hours.'
      : `A map of ${n} SSH ${n === 1 ? 'ban' : 'bans'} in the last 6 hours, by the country of the address banned.`;
  });

  /** The bans as they come, each an arc from its country to the lab, gone after a few seconds. */
  protected readonly arcs = signal<{ id: number; path: string }[]>([]);
  private seen: number | undefined;
  private next = 0;

  constructor() {
    const timers = new Set<ReturnType<typeof setTimeout>>();
    inject(DestroyRef).onDestroy(() => timers.forEach(clearTimeout));
    effect(() => {
      const bans = this.bans();
      const home = this.home();
      untracked(() => {
        // Nothing to seed the watermark from yet; wait for a real reading.
        if (!bans.length) return;
        const newest = Math.max(...bans.map((ban) => Date.parse(ban.at)));
        // What was there when the bans were first seen is not reported again.
        const before = this.seen ?? newest;
        this.seen = Math.max(before, newest);
        if (!home || isStill()) return;
        const fresh = bans
          .filter((ban) => Date.parse(ban.at) > before)
          .flatMap((ban) => {
            const path = arcPath(ban.country, home);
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
}
