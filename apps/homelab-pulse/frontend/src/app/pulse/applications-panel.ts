import { DatePipe } from '@angular/common';
import { ChangeDetectionStrategy, Component, computed, input } from '@angular/core';
import { Services } from './contracts';
import { applicationRows, applicationState, releaseNote } from './applications';
import { bytes } from './readings';

@Component({
  selector: 'app-applications-panel',
  imports: [DatePipe],
  host: { class: 'panel' },
  changeDetection: ChangeDetectionStrategy.OnPush,
  template: `
    <div class="panel-heading">
      <div>
        <h2>Applications</h2>
        <p>Compose projects, their resources and the release that runs.</p>
      </div>
    </div>
    @if (rows().length) {
      <table class="app-table">
        <thead>
          <tr>
            <th scope="col">Application</th>
            <th scope="col">Containers</th>
            <th scope="col">Memory</th>
            <th scope="col">CPU cores</th>
            <th scope="col">Restarts</th>
            <th scope="col">Release</th>
          </tr>
        </thead>
        <tbody>
          @for (row of rows(); track row.node + row.reading.alias) {
            <tr>
              <th scope="row">
                <strong>{{ row.reading.alias }}</strong>
                <small>{{ row.node }}</small>
              </th>
              <td data-label="Containers">
                <span class="chip" [class.good]="row.state.good" [class.warn]="row.state.warn">{{
                  row.state.text
                }}</span>
              </td>
              <td data-label="Memory">{{ size(row.metrics?.memoryUsageBytes) }}</td>
              <td data-label="CPU cores">{{ cores(row.metrics?.cpuUsageCores) }}</td>
              <td data-label="Restarts">{{ row.metrics?.restartCount ?? '—' }}</td>
              <td data-label="Release" [class.no-release]="!row.release?.commit && !row.note">
                @if (row.release?.commit) {
                  <code>{{ row.release?.commit }}</code>
                  <small>{{ row.release?.releasedAt | date: 'd MMM, HH:mm' }}</small>
                } @else {
                  —
                }
                @if (row.note) {
                  <small class="release-note">{{ row.note }}</small>
                }
              </td>
            </tr>
          }
        </tbody>
      </table>
    } @else {
      <p class="empty">No application readings to show.</p>
    }
  `,
})
export class ApplicationsPanel {
  readonly services = input<Services | undefined>();
  protected readonly rows = computed(() =>
    applicationRows(this.services()).map((row) => ({
      ...row,
      state: applicationState(row),
      note: releaseNote(row.release),
    })),
  );
  protected readonly size = bytes;

  protected cores(value: number | null | undefined): string {
    if (value == null) return '—';
    return value > 0 && value < 0.01 ? '<0.01' : value.toFixed(2);
  }
}
