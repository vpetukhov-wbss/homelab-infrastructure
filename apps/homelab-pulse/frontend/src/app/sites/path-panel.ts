import {
  ChangeDetectionStrategy,
  Component,
  ElementRef,
  afterRenderEffect,
  computed,
  input,
  untracked,
  viewChild,
  viewChildren,
} from '@angular/core';
import { beadDuration, beadOffsets, checkSplit, pathStops } from './check-path';
import { isStill } from './fresh';
import { SiteGlyph } from './site-glyph';
import { Site } from './sites-contracts';
import { causeText, milliseconds } from './sites';

/** The stops between the check and the app, with a bead that goes through them at each new check. */
@Component({
  selector: 'app-path-panel',
  imports: [SiteGlyph],
  host: { class: 'panel' },
  templateUrl: './path-panel.html',
  styleUrl: './path-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class PathPanel {
  private readonly bead = viewChild.required<ElementRef<HTMLElement>>('bead');
  private readonly squares = viewChildren<ElementRef<HTMLElement>>('square');
  readonly site = input.required<Site>();

  protected readonly stops = computed(() => pathStops(this.site()));
  protected readonly split = computed(() => checkSplit(this.site().lastCheck?.parts));
  /** Why there is no split to show. */
  protected readonly outcome = computed(() => {
    const { state, cause, lastCheck } = this.site();
    if (!lastCheck) return 'No check has been made yet.';
    // The receiver keeps the parts in memory: they are gone when it starts anew, the time is not.
    if (lastCheck.milliseconds !== null)
      return 'Where the time went will show with the next check.';
    if (state !== 'down') return 'The last check failed.';
    const direct = lastCheck.directMilliseconds;
    return direct === null
      ? `${causeText(cause)}.`
      : `${causeText(cause)}. Asked directly, the app still answers in ${milliseconds(direct)}.`;
  });

  protected readonly ms = milliseconds;
  private running: Animation[] = [];

  constructor() {
    const check = computed(() => this.site().lastCheck?.at);
    afterRenderEffect(() => {
      if (check()) untracked(() => this.send());
    });
  }

  /** Sends the bead once along the measured times: to the app, or as far as the check got. */
  private send(): void {
    this.running.forEach((animation) => animation.cancel());
    this.running = [];
    const bead = this.bead().nativeElement;
    const last = this.site().lastCheck;
    const stops = this.stops();
    const broken = stops.findIndex((stop) => stop.broken);
    const answered = last?.milliseconds != null;
    if (!last || (!answered && broken < 0) || document.hidden || isStill()) return;
    const reached = this.squares()
      .slice(0, answered ? undefined : broken + 1)
      .map((item) => item.nativeElement);
    const offsets = beadOffsets(reached.length, last.parts);
    const duration = beadDuration(last.milliseconds);
    bead.classList.toggle('failed', !answered);
    const field = bead.parentElement!.getBoundingClientRect();
    const frames: Keyframe[] = reached.map((square, index) => {
      const box = square.getBoundingClientRect();
      const x = box.left - field.left + box.width / 2;
      const y = box.top - field.top + box.height / 2;
      return { transform: `translate(${x}px, ${y}px)`, opacity: 1, offset: offsets[index] * 0.96 };
    });
    frames.push({ ...frames.at(-1), opacity: 0, offset: 1 });
    this.running.push(bead.animate(frames, { duration }));
    const passed = getComputedStyle(bead).backgroundColor;
    reached.forEach((square, index) => {
      this.running.push(
        square.animate([{ borderColor: passed, color: passed }, {}], {
          delay: offsets[index] * 0.96 * duration,
          duration: 700,
        }),
      );
    });
  }
}
