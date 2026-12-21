import { ChangeDetectionStrategy, Component, computed, input } from '@angular/core';

/** Every picture of the Sites pages: one line of one weight on a field of 24 by 24. */
const shapes = {
  // What a site is. The receiver sends the key; which site it belongs to is not known here.
  globe:
    'M21 12a9 9 0 1 1-18 0a9 9 0 0 1 18 0zM3 12h18M12 3c3.4 3.2 3.4 14.8 0 18M12 3c-3.4 3.2-3.4 14.8 0 18',
  inbox: 'M3.5 13.5l3-8.5h11l3 8.5V19h-17zM3.5 13.5H9l1.2 2.5h3.6l1.2-2.5h5.5',
  pulse: 'M3 12h4l3-6 4 12 3-6h4',
  food: 'M7 3v18M4 3v5a3 3 0 0 0 6 0V3M17 13v8M17 3c-2 1.5-3 4-3 7v3h3z',
  sliders:
    'M3 7h10M19 7h2M3 17h2M11 17h10M18.6 7a2.6 2.6 0 1 1-5.2 0a2.6 2.6 0 0 1 5.2 0zM10.6 17a2.6 2.6 0 1 1-5.2 0a2.6 2.6 0 0 1 5.2 0z',
  archive:
    'M4 4h16a1 1 0 0 1 1 1v3a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V5a1 1 0 0 1 1-1zM5 9v11h14V9M10 13h4',
  code: 'M8 7l-5 5 5 5M16 7l5 5-5 5M13.5 4.5l-3 15',
  logs: 'M6.5 3h11a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2h-11a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2zM8.5 8h7M8.5 12h7M8.5 16h4',
  key: 'M12.5 15.5a4.5 4.5 0 1 1-9 0a4.5 4.5 0 0 1 9 0zM11.2 12.3L20.5 3M17 6.5l3 3M14 9.5l2 2',
  queue: 'M3 6h11M3 12h11M3 18h11M18.5 5v13M15.8 15.5l2.7 2.7 2.7-2.7',
  // The way a check goes.
  probe:
    'M17 10.5a6.5 6.5 0 1 1-13 0a6.5 6.5 0 0 1 13 0zM15.3 15.3L20.5 20.5M7 10.5h1.8l1.2-2.5 1.6 5 1.2-2.5H14',
  shield: 'M12 3l8 3v6c0 4.5-3.2 7.8-8 9-4.8-1.2-8-4.5-8-9V6zM8.8 12l2.2 2.2 4.2-4.4',
  tunnel: 'M3 20v-7a9 9 0 0 1 18 0v7M8 20v-6.5a4 4 0 0 1 8 0V20M2 20h20',
  server:
    'M5 3h14a2 2 0 0 1 2 2v3.5a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2zM5 13.5h14a2 2 0 0 1 2 2V19a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-3.5a2 2 0 0 1 2-2zM7 6.8h.01M7 17.2h.01',
  // Everything else.
  lock: 'M7 11h10a2 2 0 0 1 2 2v5a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2v-5a2 2 0 0 1 2-2zM8 11V8a4 4 0 0 1 8 0v3',
  out: 'M14 4h6v6M20 4l-9 9M18 14.5V20H4V6h5.5',
  back: 'M19 12H5M11 6l-6 6 6 6',
} as const;

export type GlyphName = keyof typeof shapes;

@Component({
  selector: 'app-site-glyph',
  template: `<svg viewBox="0 0 24 24" aria-hidden="true"><path [attr.d]="shape()" /></svg>`,
  styles: `
    :host {
      display: inline-flex;
      flex: none;
    }
    svg {
      width: 1em;
      height: 1em;
      fill: none;
      stroke: currentColor;
      stroke-width: 1.75;
      stroke-linecap: round;
      stroke-linejoin: round;
    }
  `,
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class SiteGlyph {
  readonly name = input.required<GlyphName>();
  /** A key this release does not know yet is still a site. */
  protected readonly shape = computed(() => shapes[this.name()] ?? shapes.globe);
}
