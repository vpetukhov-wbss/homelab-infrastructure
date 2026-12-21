import { DatePipe, formatDate } from '@angular/common';
import {
  ChangeDetectionStrategy,
  Component,
  DestroyRef,
  ElementRef,
  afterNextRender,
  computed,
  effect,
  inject,
  input,
  signal,
  untracked,
  viewChild,
} from '@angular/core';
import { RouterLink } from '@angular/router';
import {
  LANE_HEIGHT,
  LANE_MARGIN,
  LANE_SECONDS,
  LaneDot,
  dotRadius,
  dotScale,
  dotsInWindow,
  laneDots,
  laneText,
  laneX,
  nearestDot,
} from './lanes';
import { SiteGlyph } from './site-glyph';
import { milliseconds } from './sites';
import { Site } from './sites-contracts';
import { SitesStore } from './sites-store';

interface Lane {
  site: Site;
  dots: LaneDot[];
}

/**
 * The lanes are drawn again when the dots have moved this many pixels. That is even to the eye, and
 * nine drawings a second on a wide screen, two on a phone, instead of sixty.
 */
const STEP = 0.4;
/** How long the ring round a check that has just arrived takes to spread; it needs every frame. */
const RING_MS = 700;

/** Every site's checks of the last five minutes, moving towards the left as they age. */
@Component({
  selector: 'app-lanes-panel',
  imports: [DatePipe, RouterLink, SiteGlyph],
  host: { role: 'region', 'aria-labelledby': 'lanes-title' },
  templateUrl: './lanes-panel.html',
  styleUrl: './lanes-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class LanesPanel {
  private readonly store = inject(SitesStore);
  private readonly plot = viewChild.required<ElementRef<HTMLElement>>('plot');
  private readonly canvas = viewChild.required<ElementRef<HTMLCanvasElement>>('canvas');
  readonly sites = input.required<readonly Site[]>();

  protected readonly lanes = computed<Lane[]>(() => {
    const generatedAt = this.store.snapshot()?.generatedAt ?? '';
    return this.sites().map((site) => ({ site, dots: laneDots(site.recent, generatedAt) }));
  });

  /** The dot under the pointer or the keys, by its site and time: the next answer moves it, not loses it. */
  protected readonly picked = signal<{ alias: string; time: number } | null>(null);
  protected readonly tip = computed(() => {
    const picked = this.picked();
    const row = this.lanes().findIndex((lane) => lane.site.alias === picked?.alias);
    const lane = this.lanes()[row];
    const dot = lane?.dots.find((item) => item.time === picked?.time);
    const width = untracked(this.plot).nativeElement.clientWidth;
    const x = dot ? laneX(dot.age + this.store.heldMilliseconds() / 1000, width) : -1;
    if (!dot || x < 0) return null;
    return {
      name: lane.site.name,
      answer: dot.milliseconds,
      time: dot.time,
      left: (100 * x) / width,
      y: (row + 0.5) * LANE_HEIGHT,
    };
  });

  /** The same in words: what is inside a picture is not read out. */
  protected readonly said = computed(() => {
    const at = this.tip();
    if (!at) return '';
    const answer = at.answer === null ? 'failed' : milliseconds(at.answer);
    return `${at.name}, ${formatDate(at.time, 'HH:mm:ss', 'en-US')}: ${answer}`;
  });

  protected readonly ms = milliseconds;
  private pen: CanvasRenderingContext2D | null = null;
  private frame = 0;
  private pause: ReturnType<typeof setTimeout> | undefined;
  private inView = true;
  private still = false;
  /** When the newest check of each site reached this page, on the browser's monotonic clock. */
  private readonly newest = new Map<string, { time: number; since: number }>();

  constructor() {
    effect(() => {
      this.noteArrivals(this.lanes());
      untracked(() => {
        this.draw();
        this.wake();
      });
    });
    const lifetime = inject(DestroyRef);
    afterNextRender(() => {
      const canvas = this.canvas().nativeElement;
      this.pen = canvas.getContext('2d');
      const motion = globalThis.matchMedia?.('(prefers-reduced-motion: reduce)');
      const settle = () => {
        this.still = !!motion?.matches;
        this.draw();
        this.wake();
      };
      motion?.addEventListener('change', settle);
      const size = globalThis.ResizeObserver && new ResizeObserver(() => this.draw());
      size?.observe(canvas);
      const view =
        globalThis.IntersectionObserver &&
        new IntersectionObserver(([entry]) => {
          this.inView = entry.isIntersecting;
          this.wake();
        });
      view?.observe(canvas);
      lifetime.onDestroy(() => {
        motion?.removeEventListener('change', settle);
        size?.disconnect();
        view?.disconnect();
        this.pen = null;
        this.wake();
      });
      settle();
    });
  }

  protected words(dots: readonly LaneDot[]): string {
    return laneText(dots, 0);
  }

  protected point(event: PointerEvent): void {
    const box = this.plot().nativeElement.getBoundingClientRect();
    const lane = this.lanes()[Math.floor((event.clientY - box.top) / LANE_HEIGHT)];
    const held = this.store.heldNow() / 1000;
    const dot = lane && nearestDot(lane.dots, event.clientX - box.left, box.width, held);
    this.picked.set(dot ? { alias: lane.site.alias, time: dot.time } : null);
  }

  // A tap keeps its tooltip; a mouse takes it along.
  protected leave(event: PointerEvent): void {
    if (event.pointerType === 'mouse') this.picked.set(null);
  }

  /** Left and right go through the checks of a site, up and down to the next site. */
  protected step(event: KeyboardEvent): void {
    const move = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[
      event.key
    ];
    if (!move) return;
    event.preventDefault();
    const held = this.store.heldNow() / 1000;
    const lanes = this.lanes().filter((lane) => dotsInWindow(lane.dots, held).length);
    if (!lanes.length) return;
    const picked = this.picked();
    const row = lanes.findIndex((lane) => lane.site.alias === picked?.alias);
    const lane = lanes[Math.min(lanes.length - 1, Math.max(0, row + (row < 0 ? 1 : move[1])))];
    const dots = dotsInWindow(lane.dots, held);
    // The dot at the same moment in the next lane, or the neighbour in this one.
    const time = picked?.time ?? Infinity;
    let index = dots.findIndex((dot) => dot.time >= time);
    if (index < 0) index = dots.length - 1;
    if (row >= 0) index = Math.min(dots.length - 1, Math.max(0, index + move[0]));
    this.picked.set({ alias: lane.site.alias, time: dots[index].time });
  }

  private noteArrivals(lanes: readonly Lane[]): void {
    const now = performance.now();
    for (const { site, dots } of lanes) {
      const time = dots.at(-1)?.time;
      const known = this.newest.get(site.alias);
      if (time === undefined || time === known?.time) continue;
      // What was there when the page opened has not just arrived.
      this.newest.set(site.alias, { time, since: known ? now : -Infinity });
    }
  }

  /** Draws on only while it is seen: the browser gives a hidden tab no frames. */
  private wake(): void {
    cancelAnimationFrame(this.frame);
    clearTimeout(this.pause);
    if (!this.pen || !this.inView || this.still) return;
    const next = () => (this.frame = requestAnimationFrame(loop));
    const loop = (now: number) => {
      this.draw();
      const ringing = [...this.newest.values()].some((item) => now - item.since < RING_MS);
      const speed = laneX(0, this.canvas().nativeElement.clientWidth) / LANE_SECONDS;
      if (ringing) next();
      else this.pause = setTimeout(next, (1000 * STEP) / Math.max(0.1, speed));
    };
    next();
  }

  private draw(): void {
    const pen = this.pen;
    if (!pen) return;
    const now = performance.now();
    const canvas = pen.canvas;
    const width = canvas.clientWidth;
    const lanes = this.lanes();
    const height = lanes.length * LANE_HEIGHT;
    const scale = Math.min(2, globalThis.devicePixelRatio || 1);
    if (
      canvas.width !== Math.round(width * scale) ||
      canvas.height !== Math.round(height * scale)
    ) {
      canvas.width = Math.round(width * scale);
      canvas.height = Math.round(height * scale);
      canvas.style.height = `${height}px`;
    }
    pen.setTransform(scale, 0, 0, scale, 0, 0);
    pen.clearRect(0, 0, width, height);
    pen.lineWidth = 1;
    pen.strokeStyle = '#1b2838';
    pen.beginPath();
    for (let row = 1; row < lanes.length; row++) {
      pen.moveTo(0, row * LANE_HEIGHT + 0.5);
      pen.lineTo(width, row * LANE_HEIGHT + 0.5);
    }
    for (let minute = 1; minute < LANE_SECONDS / 60; minute++) {
      const x = Math.round(laneX(minute * 60, width)) + 0.5;
      pen.moveTo(x, 0);
      pen.lineTo(x, height);
    }
    pen.stroke();

    const held = this.store.heldNow() / 1000;
    const size = dotScale(width, this.store.snapshot()?.everySeconds ?? 15);
    lanes.forEach(({ site, dots }, row) => {
      const y = (row + 0.5) * LANE_HEIGHT;
      const newest = this.newest.get(site.alias);
      for (const dot of dots) {
        const x = laneX(dot.age + held, width);
        if (x < -8) continue;
        const age = dot.time === newest?.time ? (now - newest.since) / RING_MS : 1;
        paintDot(pen, x, y, dot.milliseconds, size, this.still ? 1 : age);
      }
    });
    pen.globalAlpha = 1;
    pen.fillStyle = '#64e6c7';
    pen.fillRect(width - LANE_MARGIN, 0, 1, height);
  }
}

/** One check: a dot, or a cross where it failed. `age` is 0 as it arrives and 1 from then on. */
function paintDot(
  pen: CanvasRenderingContext2D,
  x: number,
  y: number,
  answer: number | null,
  size: number,
  age: number,
): void {
  const fade = Math.min(1, (x + 8) / 80);
  const colour = answer === null ? '#dc3c3d' : '#00a888';
  const radius = size * (answer === null ? 5 : dotRadius(answer));
  if (age < 1) {
    pen.globalAlpha = (1 - age) * 0.7;
    pen.strokeStyle = colour;
    pen.lineWidth = 1.5;
    pen.beginPath();
    pen.arc(x, y, radius + age * 13, 0, 7);
    pen.stroke();
  }
  pen.globalAlpha = fade;
  // A dark rim keeps neighbours apart.
  pen.fillStyle = '#0b111a';
  pen.beginPath();
  pen.arc(x, y, radius + 1.5 * size, 0, 7);
  pen.fill();
  if (answer === null) {
    pen.strokeStyle = '#ff6b67';
    pen.lineWidth = 1.5 + size;
    pen.lineCap = 'round';
    const arm = Math.max(3, 4 * size);
    pen.beginPath();
    pen.moveTo(x - arm, y - arm);
    pen.lineTo(x + arm, y + arm);
    pen.moveTo(x + arm, y - arm);
    pen.lineTo(x - arm, y + arm);
    pen.stroke();
    return;
  }
  pen.fillStyle = colour;
  pen.beginPath();
  pen.arc(x, y, radius * Math.min(1, 0.3 + age * 3), 0, 7);
  pen.fill();
}
