import { ChangeDetectionStrategy, Component, computed, inject } from '@angular/core';
import { AttacksPanel } from './attacks-panel';
import { GlobePanel } from './globe-panel';
import { LanesPanel } from './lanes-panel';
import { SiteCard } from './site-card';
import { SiteGlyph } from './site-glyph';
import { edgeOutage, fleetChip, formatAgo } from './sites';
import { SitesStore } from './sites-store';

@Component({
  selector: 'app-sites-page',
  imports: [AttacksPanel, GlobePanel, LanesPanel, SiteCard, SiteGlyph],
  templateUrl: './sites-page.html',
  styleUrl: './sites-page.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class SitesPage {
  protected readonly store = inject(SitesStore);
  protected readonly chip = computed(() => fleetChip(this.store.sites()));
  /** How long ago the newest check of all was made. */
  protected readonly checked = computed(() => {
    const ages = this.store
      .sites()
      .map((site) => this.store.elapsed(site.lastCheck?.at))
      .filter((age) => age !== null);
    return ages.length ? formatAgo(Math.min(...ages)) : null;
  });
  protected readonly edge = computed(() => edgeOutage(this.store.sites()));
  /** Whether the visitors' requests to any site reach this reader: the globe has nothing else. */
  protected readonly counted = computed(() => this.store.sites().some((site) => site.traffic));
  /** A stranger's answer holds no private site, and then there is no group for them either. */
  protected readonly groups = computed(() =>
    [
      { title: 'Open to everyone', icon: 'globe' as const, access: 'public' },
      { title: 'Private, only over WireGuard', icon: 'lock' as const, access: 'private' },
    ]
      .map((group) => ({
        ...group,
        sites: this.store.sites().filter((site) => site.access === group.access),
      }))
      .filter((group) => group.sites.length),
  );
}
