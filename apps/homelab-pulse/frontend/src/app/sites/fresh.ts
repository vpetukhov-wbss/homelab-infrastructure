import { Directive, ElementRef, afterRenderEffect, inject, input } from '@angular/core';

/** Whether nothing should move: the reader asked for that, or the browser cannot animate. */
export function isStill(): boolean {
  return (
    typeof globalThis.Element?.prototype.animate !== 'function' ||
    !!globalThis.matchMedia?.('(prefers-reduced-motion: reduce)').matches
  );
}

/** Lights a number up for a moment when it comes from another check than the one before. */
@Directive({ selector: '[appFresh]' })
export class Fresh {
  /** What tells one check from the next. */
  readonly appFresh = input.required<string>();

  constructor() {
    const element = inject<ElementRef<HTMLElement>>(ElementRef).nativeElement;
    let before: string | undefined;
    afterRenderEffect(() => {
      const check = this.appFresh();
      if (before !== undefined && check !== before && !isStill()) {
        element.animate([{ color: 'var(--mint)' }, {}], 900);
      }
      before = check;
    });
  }
}
