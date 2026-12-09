import { ChangeDetectionStrategy, Component, computed, input } from '@angular/core';
import { RouterLink } from '@angular/router';
import { Services } from './contracts';
import {
  kindNames,
  needsAttention,
  serviceChip,
  serviceGroups,
  serviceRows,
  signalTitle,
} from './readings';
import { serviceFacts } from './service-facts';

/** The services one machine holds: what runs on it, and how each is. */
@Component({
  selector: 'app-machine-services',
  imports: [RouterLink],
  host: { class: 'panel page-section', id: 'services' },
  styles: ':host { display: block; }',
  changeDetection: ChangeDetectionStrategy.OnPush,
  template: `
    <div class="panel-heading">
      <div>
        <h2>Services on this machine</h2>
        <p>{{ summary() }}</p>
      </div>
      <a class="button compact" routerLink="/services"
        >All services <img src="assets/f8701.svg" alt=""
      /></a>
    </div>
    @for (section of sections(); track section.id) {
      <h3 class="service-group">{{ section.title }}</h3>
      <ul class="service-list">
        @for (row of section.rows; track row.kind + row.alias) {
          <li class="service-row">
            <span class="icon-tile blue"><img [src]="'assets/' + row.icon + '.svg'" alt="" /></span>
            <span class="service-name">
              <strong>{{ row.alias }}</strong>
              <small>{{ row.name }}</small>
            </span>
            <span class="service-facts">{{ row.facts }}</span>
            <span class="chip" [class.good]="row.chip.good" [class.warn]="row.chip.warn">{{
              row.chip.text
            }}</span>
            @for (title of row.asks; track $index) {
              <span class="service-ask">{{ title }}</span>
            }
          </li>
        }
      </ul>
    } @empty {
      <p class="empty" role="status">{{ empty() }}</p>
    }
  `,
})
export class MachineServices {
  readonly services = input<Services | undefined>();
  readonly alias = input.required<string>();
  /** The request for the services failed, and nothing earlier is on hand. */
  readonly failed = input(false);

  private readonly rows = computed(() =>
    serviceRows(this.services())
      .filter((row) => row.node === this.alias())
      .map((row) => ({
        kind: row.kind,
        alias: row.alias,
        icon: row.icon,
        name: kindNames[row.kind],
        facts: serviceFacts(row.kind, row.metrics).join(' · '),
        chip: serviceChip(row),
        asks: row.signals
          .filter((signal) => needsAttention([signal]))
          .map((signal) => signalTitle(signal)),
        attention: needsAttention(row.signals),
      })),
  );
  protected readonly sections = computed(() =>
    serviceGroups
      .map((group) => ({
        id: group.id,
        title: group.title,
        rows: this.rows().filter((row) => group.kinds.includes(row.kind)),
      }))
      .filter((section) => section.rows.length),
  );
  protected readonly summary = computed(() => {
    const rows = this.rows();
    if (!rows.length) return 'What runs here, and how each service is doing.';
    const asking = rows.filter((row) => row.attention).length;
    const total = `${rows.length} ${rows.length === 1 ? 'service' : 'services'}`;
    return asking ? `${total} · ${asking} need${asking === 1 ? 's' : ''} attention` : total;
  });
  protected readonly empty = computed(() => {
    if (this.services()) return 'No services are published for this machine.';
    return this.failed()
      ? 'Service readings are temporarily unavailable.'
      : 'Loading service readings…';
  });
}
