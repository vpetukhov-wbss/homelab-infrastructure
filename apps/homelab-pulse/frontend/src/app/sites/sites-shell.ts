import {
  ChangeDetectionStrategy,
  Component,
  DestroyRef,
  ElementRef,
  ViewEncapsulation,
  afterNextRender,
  afterRenderEffect,
  computed,
  inject,
  signal,
  viewChild,
} from '@angular/core';
import { toSignal } from '@angular/core/rxjs-interop';
import { NavigationEnd, Router, RouterLink, RouterOutlet } from '@angular/router';
import { filter } from 'rxjs';
import { SiteGlyph } from './site-glyph';
import { stateWord } from './sites';
import { SitesStore } from './sites-store';

/** The row with every site under the header, and the page of the one that is open under it. */
@Component({
  selector: 'app-sites-shell',
  imports: [RouterLink, RouterOutlet, SiteGlyph],
  providers: [SitesStore],
  templateUrl: './sites-shell.html',
  styleUrl: './sites-shell.scss',
  // What the pages under it share is styled here, so that it loads with them and not with the rest.
  encapsulation: ViewEncapsulation.None,
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class SitesShell {
  private readonly router = inject(Router);
  protected readonly store = inject(SitesStore);
  protected readonly stateWord = stateWord;
  private readonly row = viewChild.required<ElementRef<HTMLElement>>('row');
  protected readonly moreLeft = signal(false);
  protected readonly moreRight = signal(false);

  private readonly arrived = toSignal(
    this.router.events.pipe(filter((event) => event instanceof NavigationEnd)),
  );
  /** The alias of the site whose page is open; null on the list of them all. */
  protected readonly current = computed(() => {
    this.arrived();
    const address = this.router.parseUrl(this.router.url).root.children['primary'];
    return address?.segments[1]?.path ?? null;
  });
  protected readonly firstPrivate = computed(
    () => this.store.sites().find((site) => site.access === 'private')?.alias,
  );
  /** Which sites there are: a new state of one of them does not move the row under the reader. */
  private readonly aliases = computed(() =>
    this.store
      .sites()
      .map((site) => site.alias)
      .join(),
  );

  constructor() {
    afterRenderEffect(() => {
      this.current();
      this.aliases();
      const row = this.row().nativeElement;
      const here = row.querySelector<HTMLElement>('[aria-current]');
      if (here) row.scrollLeft = here.offsetLeft - (row.clientWidth - here.offsetWidth) / 2;
      this.measure();
    });
    const lifetime = inject(DestroyRef);
    afterNextRender(() => {
      if (typeof ResizeObserver === 'undefined') return;
      const watcher = new ResizeObserver(() => this.measure());
      watcher.observe(this.row().nativeElement);
      lifetime.onDestroy(() => watcher.disconnect());
    });
  }

  /** The ends of the row fade where there is more of it. */
  protected measure(): void {
    const row = this.row().nativeElement;
    this.moreLeft.set(row.scrollLeft > 4);
    this.moreRight.set(row.scrollLeft < row.scrollWidth - row.clientWidth - 4);
  }

  // The address stays as it is: a fragment would be one more entry to go back through.
  protected skip(event: Event, content: HTMLElement): void {
    event.preventDefault();
    content.focus();
  }
}
