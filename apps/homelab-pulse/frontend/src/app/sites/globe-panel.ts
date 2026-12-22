import { formatDate } from '@angular/common';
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
  untracked,
  viewChild,
} from '@angular/core';
import { countryName } from './geo';
import {
  Seen,
  Turn,
  along,
  angleBetween,
  arcPoints,
  countryVector,
  flightMs,
  globeTurn,
  gridLines,
  landVectors,
  see,
} from './globe';
import { Site, SiteRequest, SiteResult, siteResults } from './sites-contracts';
import { SitesStore } from './sites-store';
import { count, resultColour, resultWord } from './visits';

/**
 * The globe shows a request this long after it came: by then the edge's count of it has nearly
 * always reached the page, and the requests keep the time that was between them.
 */
const BEHIND_MS = 25_000;
/** So many of the requests the globe has shown are listed beside it. */
const LISTED = 8;
/** A request whose turn passed this long ago, while the globe could not be drawn, is left out. */
const LATE_MS = 4000;
/** More arcs at once would be a tangle; more waiting would only come late. */
const FLYING = 40;
const WAITING = 400;
/** How long an arc takes to fade once it has come, and a ring to spread. */
const FADE_MS = 1100;
const RING_MS = 900;
/** Room round the globe for the arcs that rise past its edge, in radii. */
const ROOM = 1.3;

/** One visitor's request, with the site it went to. */
interface Asked {
  key: string;
  site: string;
  alias: string;
  /** When the edge answered it, by its clock. */
  time: number;
  request: SiteRequest;
}

/** An arc on its way: the points of its way as seen, and when it set off, on the browser's clock. */
interface Flight {
  result: SiteResult;
  /** Empty for a request from the lab's own country: it only rings there. */
  way: Seen[];
  start: number;
  duration: number;
}

/** Where the globe is on the canvas, in CSS pixels. */
interface Place {
  x: number;
  y: number;
  r: number;
}

/**
 * Every visitor's request to the sites, as an arc from the country its address is registered to,
 * over a globe, to the lab: half a minute late, so that they come at the pace they came.
 */
@Component({
  selector: 'app-globe-panel',
  host: { class: 'panel', role: 'region', 'aria-labelledby': 'globe-title' },
  templateUrl: './globe-panel.html',
  styleUrl: './globe-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class GlobePanel {
  private readonly store = inject(SitesStore);
  private readonly canvas = viewChild.required<ElementRef<HTMLCanvasElement>>('canvas');
  readonly sites = input.required<readonly Site[]>();
  /** The country the lab is in, where every arc ends. */
  readonly home = input.required<string>();

  protected readonly owner = computed(() => !!this.store.snapshot()?.owner);
  protected readonly colour = resultColour;
  protected readonly word = resultWord;
  protected readonly results = siteResults;

  /** Every visitor's request of the last five minutes, newest first. The lab's own have no country. */
  private readonly asked = computed<Asked[]>(() =>
    this.sites()
      .flatMap((site) =>
        (site.traffic?.recent ?? [])
          .filter((request) => request.from !== 'own')
          .map((request) => ({
            key: `${site.alias} ${request.at} ${request.result} ${request.from} ${request.milliseconds}`,
            site: site.name,
            alias: site.alias,
            time: Date.parse(request.at),
            request,
          })),
      )
      .filter((item) => Number.isFinite(item.time))
      .sort((a, b) => b.time - a.time),
  );

  /** What the globe has shown by now: the requests of the last five minutes up to half a minute ago. */
  private readonly shown = computed(
    () => {
      const until =
        Date.parse(this.store.snapshot()?.generatedAt ?? '') +
        this.store.heldMilliseconds() -
        BEHIND_MS;
      return this.asked().filter((item) => item.time <= until);
    },
    { equal: (a, b) => a.length === b.length && a.every((item, i) => item.key === b[i].key) },
  );

  /**
   * The latest requests on the globe. A page asks for its parts together, so the requests alike that came
   * in the same second are one line, with how many they were.
   */
  protected readonly listed = computed(() => {
    const rows: {
      key: string;
      result: SiteResult;
      country: string;
      about: string;
      time: string;
      times: number;
    }[] = [];
    for (const item of this.shown()) {
      const row = {
        key: item.key,
        result: item.request.result,
        country: item.request.country ? countryName(item.request.country) : 'Not known',
        about: [
          item.site,
          item.request.from === 'person' ? 'a person' : 'a bot',
          resultWord[item.request.result].toLowerCase(),
        ].join(' · '),
        time: formatDate(item.time, 'HH:mm:ss', 'en-US'),
        times: 1,
      };
      const last = rows.at(-1);
      if (
        last &&
        last.country === row.country &&
        last.about === row.about &&
        last.time === row.time
      ) {
        last.times++;
        continue;
      }
      if (rows.length === LISTED) break;
      // Two requests alike to the millisecond, of different countries, are still two lines.
      if (rows.some((other) => other.key === row.key)) row.key += ` ${rows.length}`;
      rows.push(row);
    }
    return rows.map((row) => ({
      ...row,
      label: row.times > 1 ? `${row.country} ×${row.times}` : row.country,
    }));
  });

  protected readonly words = computed(() => {
    const shown = this.shown();
    if (!shown.length) return 'A globe with no visitors’ requests in the last five minutes.';
    const countries = new Set(shown.flatMap((item) => item.request.country ?? []));
    const from = countries.size === 1 ? 'one country' : `${count(countries.size)} countries`;
    const requests = shown.length === 1 ? 'one request' : `${count(shown.length)} requests`;
    return `A globe with ${requests} of visitors in the last five minutes, from ${from}; the latest came from ${this.listed()[0].country}.`;
  });

  private pen: CanvasRenderingContext2D | null = null;
  /** The globe without the arcs, drawn once for each size. */
  private backdrop: HTMLCanvasElement | null = null;
  private turn: Turn | null = null;
  private lab: Seen | null = null;
  private frame = 0;
  private timer: ReturnType<typeof setTimeout> | undefined;
  private inView = true;
  private still = false;
  /** The newest request of each site the globe has been given, by the edge's clock. */
  private readonly given = new Map<string, number>();
  /** The requests still to come, soonest first, by the browser's monotonic clock. */
  private waiting: { due: number; item: Asked }[] = [];
  private flying: Flight[] = [];

  constructor() {
    effect(() => {
      const home = this.home();
      untracked(() => {
        this.turn = globeTurn(home);
        const lab = countryVector(home);
        this.lab = this.turn && lab && see(this.turn, lab);
        this.backdrop = null;
        this.flying = [];
        this.draw();
      });
    });
    effect(() => {
      const asked = this.asked();
      untracked(() => this.plan(asked));
    });
    // Without motion the latest requests stand on the globe as whole arcs.
    effect(() => {
      this.shown();
      if (untracked(() => this.still)) untracked(() => this.draw());
    });
    const lifetime = inject(DestroyRef);
    afterNextRender(() => {
      const canvas = this.canvas().nativeElement;
      this.pen = canvas.getContext('2d');
      const motion = globalThis.matchMedia?.('(prefers-reduced-motion: reduce)');
      const settle = () => {
        this.still = !!motion?.matches;
        this.flying = [];
        this.draw();
      };
      motion?.addEventListener('change', settle);
      const size =
        globalThis.ResizeObserver &&
        new ResizeObserver(() => {
          this.backdrop = null;
          this.draw();
        });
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
        cancelAnimationFrame(this.frame);
      });
      settle();
    });
    lifetime.onDestroy(() => clearTimeout(this.timer));
  }

  /** Gives the globe the requests it has not had yet, each to come half a minute after it came. */
  private plan(asked: readonly Asked[]): void {
    const snapshot = this.store.snapshot();
    if (!snapshot) return;
    // The receiver's clock now; what came more than half a minute before the page opened is past.
    const clock = Date.parse(snapshot.generatedAt) + this.store.heldNow();
    const now = performance.now();
    for (const site of this.sites()) {
      if (!this.given.has(site.alias)) this.given.set(site.alias, clock - BEHIND_MS);
    }
    const fresh = asked.filter((item) => item.time > (this.given.get(item.alias) ?? Infinity));
    for (const item of fresh) {
      this.given.set(item.alias, Math.max(this.given.get(item.alias)!, item.time));
      this.waiting.push({ due: now + item.time + BEHIND_MS - clock, item });
    }
    if (!fresh.length) return;
    this.waiting.sort((a, b) => a.due - b.due);
    this.waiting.splice(0, Math.max(0, this.waiting.length - WAITING));
    this.pump();
  }

  /** Sets off what is due, and waits for what comes next. */
  private pump(): void {
    clearTimeout(this.timer);
    const now = performance.now();
    let due = 0;
    while (due < this.waiting.length && this.waiting[due].due <= now) {
      const { due: at, item } = this.waiting[due++];
      if (now - at <= LATE_MS && this.moving()) this.launch(item, now);
    }
    this.waiting.splice(0, due);
    this.flying.splice(0, Math.max(0, this.flying.length - FLYING));
    if (this.waiting.length) {
      this.timer = setTimeout(() => this.pump(), this.waiting[0].due - now);
    }
    if (due) this.wake();
  }

  /** Whether arcs fly now: the globe is drawn and in sight, and the reader has not asked for stillness. */
  private moving(): boolean {
    return !!this.pen && this.inView && !this.still && !globalThis.document?.hidden;
  }

  private launch(item: Asked, now: number): void {
    const home = this.home();
    const country = item.request.country;
    const to = countryVector(home);
    const from = country && countryVector(country);
    // A request from no known place is listed, but has no arc.
    if (!this.turn || !to || !from) return;
    const turn = this.turn;
    this.flying.push({
      result: item.request.result,
      way: country === home ? [] : arcPoints(from, to).map((point) => see(turn, point)),
      start: now,
      duration: country === home ? 0 : flightMs(angleBetween(from, to)),
    });
  }

  /** Draws on only while an arc is on its way and the globe is seen. */
  private wake(): void {
    cancelAnimationFrame(this.frame);
    if (!this.pen) return;
    const loop = (now: number) => {
      this.flying = this.flying.filter(
        (flight) => now - flight.start < flight.duration + Math.max(FADE_MS, RING_MS),
      );
      this.draw(now);
      if (this.flying.length && this.inView) this.frame = requestAnimationFrame(loop);
    };
    this.frame = requestAnimationFrame(loop);
  }

  private draw(now = performance.now()): void {
    const pen = this.pen;
    if (!pen) return;
    const canvas = pen.canvas;
    const width = canvas.clientWidth;
    const height = canvas.clientHeight;
    const scale = Math.min(2, globalThis.devicePixelRatio || 1);
    if (
      canvas.width !== Math.round(width * scale) ||
      canvas.height !== Math.round(height * scale)
    ) {
      canvas.width = Math.round(width * scale);
      canvas.height = Math.round(height * scale);
      this.backdrop = null;
    }
    const place: Place = { x: width / 2, y: height / 2, r: Math.min(width, height) / 2 / ROOM };
    if (!this.backdrop && this.turn) {
      this.backdrop = paintGlobe(canvas.width, canvas.height, scale, place, this.turn);
    }
    pen.setTransform(1, 0, 0, 1, 0, 0);
    pen.clearRect(0, 0, canvas.width, canvas.height);
    if (this.backdrop) pen.drawImage(this.backdrop, 0, 0);
    pen.setTransform(scale, 0, 0, scale, 0, 0);
    pen.lineCap = 'round';
    if (this.still) this.paintStill(pen, place);
    for (const flight of this.flying) paintFlight(pen, flight, now, place, this.lab);
    if (this.lab?.shown) paintLab(pen, this.lab, place);
    pen.globalAlpha = 1;
  }

  /** The latest requests as whole arcs, for a reader who asked that nothing move. */
  private paintStill(pen: CanvasRenderingContext2D, place: Place): void {
    const home = this.home();
    const to = countryVector(home);
    if (!this.turn || !to) return;
    const turn = this.turn;
    for (const item of this.shown().slice(0, LISTED)) {
      const from = item.request.country && countryVector(item.request.country);
      if (!from || item.request.country === home) continue;
      const way = arcPoints(from, to).map((point) => see(turn, point));
      pen.strokeStyle = resultColour[item.request.result];
      pen.globalAlpha = 0.7;
      pen.lineWidth = 1.4;
      trace(pen, way, 0, way.length - 1, place);
    }
  }
}

/** A way from one step along it to another, left out where it is behind the globe. */
function trace(
  pen: CanvasRenderingContext2D,
  way: readonly Seen[],
  from: number,
  to: number,
  place: Place,
): void {
  if (!way.length || to <= from) return;
  pen.beginPath();
  let drawing = false;
  const first = Math.floor(from);
  const last = Math.ceil(to);
  for (let step = first; step <= last; step++) {
    const point = along(way, Math.min(to, Math.max(from, step)));
    if (!point.shown) {
      drawing = false;
      continue;
    }
    const x = place.x + point.x * place.r;
    const y = place.y + point.y * place.r;
    if (drawing) pen.lineTo(x, y);
    else pen.moveTo(x, y);
    drawing = true;
  }
  pen.stroke();
}

/** A ring that spreads from a point and fades: `share` 0 as it begins, 1 once it is gone. */
function paintRing(
  pen: CanvasRenderingContext2D,
  point: Seen,
  share: number,
  colour: string,
  place: Place,
): void {
  if (share < 0 || share >= 1 || !point.shown) return;
  pen.globalAlpha = (1 - share) * 0.8;
  pen.strokeStyle = colour;
  pen.lineWidth = 1.5;
  pen.beginPath();
  pen.arc(place.x + point.x * place.r, place.y + point.y * place.r, 2 + share * 14, 0, 7);
  pen.stroke();
}

/** One arc on its way: the way it has come, faint, a bright head, and a ring where it lands. */
function paintFlight(
  pen: CanvasRenderingContext2D,
  flight: Flight,
  now: number,
  place: Place,
  lab: Seen | null,
): void {
  const age = now - flight.start;
  const colour = resultColour[flight.result];
  const way = flight.way;
  if (way.length) {
    const last = way.length - 1;
    const travel = Math.min(1, age / flight.duration);
    // It sets off slowly, is fastest in the middle and slows down as it comes.
    const head = (0.5 - 0.5 * Math.cos(Math.PI * travel)) * last;
    const fade = age <= flight.duration ? 1 : Math.max(0, 1 - (age - flight.duration) / FADE_MS);
    pen.strokeStyle = colour;
    pen.globalAlpha = 0.5 * fade;
    pen.lineWidth = 1.2;
    trace(pen, way, 0, head, place);
    if (travel < 1) {
      pen.globalAlpha = 0.95;
      pen.lineWidth = 2.2;
      trace(pen, way, Math.max(0, head - last * 0.14), head, place);
      const point = along(way, head);
      if (point.shown) {
        const x = place.x + point.x * place.r;
        const y = place.y + point.y * place.r;
        pen.fillStyle = colour;
        pen.globalAlpha = 0.25;
        pen.beginPath();
        pen.arc(x, y, 6, 0, 7);
        pen.fill();
        pen.fillStyle = '#f2f6fb';
        pen.globalAlpha = 1;
        pen.beginPath();
        pen.arc(x, y, 2, 0, 7);
        pen.fill();
      }
    }
    paintRing(pen, way[0], age / RING_MS, colour, place);
  }
  if (lab) paintRing(pen, lab, (age - flight.duration) / RING_MS, colour, place);
}

/** The lab: where every arc ends. */
function paintLab(pen: CanvasRenderingContext2D, lab: Seen, place: Place): void {
  const x = place.x + lab.x * place.r;
  const y = place.y + lab.y * place.r;
  pen.globalAlpha = 0.35;
  pen.strokeStyle = '#f2f6fb';
  pen.lineWidth = 1;
  pen.beginPath();
  pen.arc(x, y, 5.5, 0, 7);
  pen.stroke();
  pen.globalAlpha = 1;
  pen.fillStyle = '#f2f6fb';
  pen.beginPath();
  pen.arc(x, y, 2.4, 0, 7);
  pen.fill();
}

/** The globe itself, lit from the upper left: its air, the sea, the lines of the grid and the land. */
function paintGlobe(
  width: number,
  height: number,
  scale: number,
  place: Place,
  turn: Turn,
): HTMLCanvasElement | null {
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const pen = canvas.getContext('2d');
  if (!pen) return null;
  pen.setTransform(scale, 0, 0, scale, 0, 0);
  const { x, y, r } = place;
  const air = pen.createRadialGradient(x, y, r * 0.97, x, y, r * 1.16);
  air.addColorStop(0, 'rgba(100, 230, 199, 0.16)');
  air.addColorStop(1, 'rgba(100, 230, 199, 0)');
  pen.fillStyle = air;
  pen.beginPath();
  pen.arc(x, y, r * 1.16, 0, 7);
  pen.fill();
  const sea = pen.createRadialGradient(x - r * 0.35, y - r * 0.4, r * 0.05, x, y, r);
  sea.addColorStop(0, '#1a2d45');
  sea.addColorStop(1, '#0a121c');
  pen.fillStyle = sea;
  pen.beginPath();
  pen.arc(x, y, r, 0, 7);
  pen.fill();

  pen.strokeStyle = '#1f3249';
  pen.lineWidth = 1;
  for (const line of gridLines()) {
    const way = line.map((point) => see(turn, point));
    trace(pen, way, 0, way.length - 1, place);
  }

  // The nearer to the edge, the dimmer and the flatter: by how much each dot faces the reader.
  const shades = 5;
  const dots = Array.from({ length: shades }, () => new Path2D());
  const size = r * 0.015;
  for (const point of landVectors()) {
    const seen = see(turn, point);
    if (seen.z <= 0.03) continue;
    const shade = Math.min(shades - 1, Math.floor(seen.z * shades));
    const radius = size * (0.55 + 0.45 * seen.z);
    dots[shade].moveTo(x + seen.x * r + radius, y + seen.y * r);
    dots[shade].arc(x + seen.x * r, y + seen.y * r, radius, 0, 7);
  }
  pen.fillStyle = '#4d6b8f';
  dots.forEach((path, shade) => {
    pen.globalAlpha = 0.3 + (0.7 * (shade + 1)) / shades;
    pen.fill(path);
  });
  pen.globalAlpha = 1;
  pen.strokeStyle = 'rgba(100, 230, 199, 0.3)';
  pen.beginPath();
  pen.arc(x, y, r, 0, 7);
  pen.stroke();
  return canvas;
}
