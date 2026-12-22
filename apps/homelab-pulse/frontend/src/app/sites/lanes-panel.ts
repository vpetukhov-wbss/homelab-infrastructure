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
import { countryName } from './geo';
import {
  LANE_HEIGHT,
  LANE_MARGIN,
  LANE_SECONDS,
  LaneDot,
  LaneRequest,
  dotRadius,
  dotScale,
  dotsInWindow,
  laneDots,
  laneRequests,
  laneText,
  laneX,
  nearestDot,
  requestsText,
} from './lanes';
import { SiteGlyph } from './site-glyph';
import { milliseconds } from './sites';
import { Site, SiteRequestCounts, siteResults } from './sites-contracts';
import { SitesStore } from './sites-store';
import { count, requestTotal, resultColour, resultWord, visitorText } from './visits';

interface Lane {
  site: Site;
  /** The checks. */
  dots: LaneDot[];
  /** Visitors' requests, where they are counted and published. */
  requests: LaneRequest[];
}

type Kind = 'check' | 'request';

/** When the newest mark of one kind on a lane came, and what was newest before it. */
interface Arrival {
  newest: number;
  before: number;
  since: number;
}

/**
 * The lanes are drawn again when the dots have moved this many pixels. That is even to the eye, and
 * nine drawings a second on a wide screen, two on a phone, instead of sixty.
 */
const STEP = 0.4;
/** How long the ring round a check that has just arrived takes to spread; it needs every frame. */
const RING_MS = 700;

/** Every site's requests and checks of the last five minutes, moving towards the left as they age. */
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
    return this.sites().map((site) => ({
      site,
      dots: laneDots(site.recent, generatedAt),
      requests: laneRequests(site.traffic, generatedAt),
    }));
  });
  /** Whether any lane shows requests: the legend has no words for what is not there. */
  protected readonly counted = computed(() => this.sites().some((site) => site.traffic));
  private readonly owner = computed(() => !!this.store.snapshot()?.owner);

  /** The mark under the pointer or the keys, by its site and time: the next answer moves it, not loses it. */
  protected readonly picked = signal<{ alias: string; kind: Kind; time: number } | null>(null);
  protected readonly tip = computed(() => {
    const picked = this.picked();
    const row = this.lanes().findIndex((lane) => lane.site.alias === picked?.alias);
    const lane = this.lanes()[row];
    const marks: readonly LaneDot[] = picked?.kind === 'request' ? lane?.requests : lane?.dots;
    const mark = marks?.find((item) => item.time === picked?.time);
    const width = untracked(this.plot).nativeElement.clientWidth;
    const x = mark ? laneX(mark.age + this.store.heldMilliseconds() / 1000, width) : -1;
    if (!mark || x < 0) return null;
    const request = picked?.kind === 'request' ? (mark as LaneRequest) : null;
    return {
      name: lane.site.name,
      answer: mark.milliseconds,
      request,
      who: request && visitorText(request, this.owner()),
      country: request?.country ? countryName(request.country) : null,
      time: mark.time,
      left: (100 * x) / width,
      y: (row + 0.5) * LANE_HEIGHT,
    };
  });

  /** The same in words: what is inside a picture is not read out. */
  protected readonly said = computed(() => {
    const at = this.tip();
    if (!at) return '';
    const when = `${at.name}, ${formatDate(at.time, 'HH:mm:ss', 'en-US')}`;
    const took = at.answer === null ? '' : ` in ${milliseconds(at.answer)}`;
    if (!at.request) return `${when}: check ${at.answer === null ? 'failed' : `answered${took}`}`;
    const from = at.country ? `, registered in ${at.country}` : '';
    return `${when}: request ${resultWord[at.request.result].toLowerCase()}${took}, ${at.who!.toLowerCase()}${from}`;
  });

  protected readonly ms = milliseconds;
  protected readonly colour = resultColour;
  protected readonly word = resultWord;
  protected readonly results = siteResults;
  private pen: CanvasRenderingContext2D | null = null;
  private frame = 0;
  private pause: ReturnType<typeof setTimeout> | undefined;
  private inView = true;
  private still = false;
  /** When the newest marks of each lane reached this page, on the browser's monotonic clock. */
  private readonly arrivals = new Map<string, Arrival>();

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

  protected words(lane: Lane): string {
    const checks = laneText(lane.dots, 0);
    return lane.site.traffic ? `${requestsText(lane.requests, 0)}; ${checks}` : checks;
  }

  protected total(counts: SiteRequestCounts): string {
    return count(requestTotal(counts));
  }

  protected point(event: PointerEvent): void {
    const box = this.plot().nativeElement.getBoundingClientRect();
    const lane = this.lanes()[Math.floor((event.clientY - box.top) / LANE_HEIGHT)];
    const held = this.store.heldNow() / 1000;
    const x = event.clientX - box.left;
    const request = lane && nearestDot(lane.requests, x, box.width, held);
    const dot = lane && nearestDot(lane.dots, x, box.width, held);
    // A request wins over a check at the same place: there are fewer of them to find.
    const away = (mark: LaneDot | null) =>
      mark ? Math.abs(laneX(mark.age + held, box.width) - x) : Infinity;
    const kind: Kind | null =
      request && away(request) <= away(dot) ? 'request' : dot ? 'check' : null;
    const mark = kind === 'request' ? request : dot;
    this.picked.set(kind && mark ? { alias: lane.site.alias, kind, time: mark.time } : null);
  }

  // A tap keeps its tooltip; a mouse takes it along.
  protected leave(event: PointerEvent): void {
    if (event.pointerType === 'mouse') this.picked.set(null);
  }

  /** Left and right go through the requests and checks of a site, up and down to the next site. */
  protected step(event: KeyboardEvent): void {
    const move = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] }[
      event.key
    ];
    if (!move) return;
    event.preventDefault();
    const held = this.store.heldNow() / 1000;
    const marksOf = (lane: Lane) =>
      [
        ...dotsInWindow(lane.dots, held).map((mark) => ({
          kind: 'check' as Kind,
          time: mark.time,
        })),
        ...dotsInWindow(lane.requests, held).map((mark) => ({
          kind: 'request' as Kind,
          time: mark.time,
        })),
      ].sort((a, b) => a.time - b.time);
    const lanes = this.lanes().filter((lane) => marksOf(lane).length);
    if (!lanes.length) return;
    const picked = this.picked();
    const row = lanes.findIndex((lane) => lane.site.alias === picked?.alias);
    const lane = lanes[Math.min(lanes.length - 1, Math.max(0, row + (row < 0 ? 1 : move[1])))];
    const marks = marksOf(lane);
    // The mark at the same moment in the next lane, or the neighbour in this one.
    const time = picked?.time ?? Infinity;
    let index = marks.findIndex((mark) =>
      mark.time === time ? mark.kind === picked?.kind : mark.time > time,
    );
    if (index < 0) index = marks.length - 1;
    if (row >= 0) index = Math.min(marks.length - 1, Math.max(0, index + move[0]));
    this.picked.set({ alias: lane.site.alias, ...marks[index] });
  }

  private noteArrivals(lanes: readonly Lane[]): void {
    const now = performance.now();
    for (const { site, dots, requests } of lanes) {
      for (const [kind, marks] of [
        ['check', dots],
        ['request', requests],
      ] as const) {
        const newest = Math.max(...marks.map((mark) => mark.time));
        const key = `${kind} ${site.alias}`;
        const known = this.arrivals.get(key);
        if (!marks.length || newest <= (known?.newest ?? -Infinity)) continue;
        // What was there when the page opened has not just arrived.
        this.arrivals.set(key, {
          newest,
          before: known?.newest ?? Infinity,
          since: known ? now : -Infinity,
        });
      }
    }
  }

  /** How far the ring round a mark has spread: 0 as it arrives, 1 once it is gone. */
  private ring(kind: Kind, alias: string, time: number, now: number): number {
    const arrival = this.arrivals.get(`${kind} ${alias}`);
    if (this.still || !arrival || time <= arrival.before) return 1;
    return Math.min(1, (now - arrival.since) / RING_MS);
  }

  /** Draws on only while it is seen: the browser gives a hidden tab no frames. */
  private wake(): void {
    cancelAnimationFrame(this.frame);
    clearTimeout(this.pause);
    if (!this.pen || !this.inView || this.still) return;
    const next = () => (this.frame = requestAnimationFrame(loop));
    const loop = (now: number) => {
      this.draw();
      const ringing = [...this.arrivals.values()].some((item) => now - item.since < RING_MS);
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
    // Requests come at any time, so the dots shrink only by the room between the checks.
    const size = dotScale(width, this.store.snapshot()?.everySeconds ?? 15);
    lanes.forEach(({ site, dots, requests }, row) => {
      const y = (row + 0.5) * LANE_HEIGHT;
      for (const dot of dots) {
        const x = laneX(dot.age + held, width);
        if (x < -8) continue;
        paintTick(
          pen,
          x,
          y,
          dot.milliseconds === null,
          this.ring('check', site.alias, dot.time, now),
        );
      }
      for (const request of requests) {
        const x = laneX(request.age + held, width);
        if (x < -8) continue;
        const age = this.ring('request', site.alias, request.time, now);
        paintDot(pen, x, y, request, size, age);
      }
    });
    pen.globalAlpha = 1;
    pen.fillStyle = '#64e6c7';
    pen.fillRect(width - LANE_MARGIN, 0, 1, height);
  }
}

/** How much a mark near the left edge has faded on its way out. */
function fading(x: number): number {
  return Math.min(1, (x + 8) / 80);
}

/** The ring round a mark that has just arrived. `age` is 0 as it arrives and 1 from then on. */
function paintRing(
  pen: CanvasRenderingContext2D,
  x: number,
  y: number,
  radius: number,
  colour: string,
  age: number,
): void {
  if (age >= 1) return;
  pen.globalAlpha = (1 - age) * 0.7;
  pen.strokeStyle = colour;
  pen.lineWidth = 1.5;
  pen.beginPath();
  pen.arc(x, y, radius + age * 13, 0, 7);
  pen.stroke();
}

/** One of the lab's own checks: a thin tick, a longer red one where it failed. */
function paintTick(
  pen: CanvasRenderingContext2D,
  x: number,
  y: number,
  failed: boolean,
  age: number,
): void {
  const colour = failed ? '#dc3c3d' : '#58708d';
  const half = failed ? 8 : 5;
  paintRing(pen, x, y, half, colour, age);
  pen.globalAlpha = 0.9 * fading(x);
  pen.fillStyle = colour;
  pen.fillRect(x - 1, y - half, 2, 2 * half);
}

/** One request: a dot in the colour of its answer, the larger the longer it took. */
function paintDot(
  pen: CanvasRenderingContext2D,
  x: number,
  y: number,
  request: LaneRequest,
  size: number,
  age: number,
): void {
  const colour = resultColour[request.result];
  const radius = size * dotRadius(request.milliseconds ?? 0);
  paintRing(pen, x, y, radius, colour, age);
  pen.globalAlpha = fading(x);
  // A dark rim keeps neighbours apart.
  pen.fillStyle = '#0b111a';
  pen.beginPath();
  pen.arc(x, y, radius + 1.5 * size, 0, 7);
  pen.fill();
  pen.fillStyle = colour;
  pen.beginPath();
  pen.arc(x, y, radius * Math.min(1, 0.3 + age * 3), 0, 7);
  pen.fill();
}
