import { ChangeDetectionStrategy, Component, inject } from '@angular/core';
import { RouterLink, RouterLinkActive, RouterOutlet } from '@angular/router';
import { OverviewStore } from './pulse/overview-store';
import { repository } from './pulse/readings';
import { VisitorsPanel } from './pulse/visitors-panel';
import { VisitorsStore } from './pulse/visitors-store';
import { visitorCount } from './pulse/visitors';

@Component({
  selector: 'app-root',
  imports: [RouterOutlet, RouterLink, RouterLinkActive, VisitorsPanel],
  templateUrl: './app.html',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class App {
  protected readonly overview = inject(OverviewStore);
  protected readonly visitors = inject(VisitorsStore);
  protected readonly count = visitorCount;
  protected readonly repository = repository;
  protected readonly navigation = [
    { href: '/', label: 'Overview', desktop: '7196a', mobile: '02e23' },
    { href: '/machines', label: 'Machines', desktop: '1e930', mobile: '0fa55' },
    { href: '/services', label: 'Services', desktop: '47465', mobile: 'e92d4' },
    { href: '/pipelines', label: 'Pipelines', desktop: '3c1f8', mobile: '3c1f9' },
    { href: '/engineering', label: 'Engineering', desktop: '07ea0', mobile: 'b4e37' },
  ];
}
