import { ChangeDetectionStrategy, Component, inject } from '@angular/core';
import { VisitorsStore } from './visitors-store';
import { ago, visitorCount } from './visitors';

@Component({
  selector: 'app-visitors-panel',
  host: { class: 'panel visitors-panel' },
  changeDetection: ChangeDetectionStrategy.OnPush,
  template: `
    <div class="panel-heading">
      <div>
        <h2>Recent visitors</h2>
        <p>
          @if (store.snapshot()?.masked === false) {
            Full addresses: you are on the owner's network.
          } @else {
            The last 20 addresses, network part only.
          }
        </p>
      </div>
    </div>
    @if (store.snapshot(); as visitors) {
      <dl class="visitor-totals">
        <div>
          <dt>Unique visitors</dt>
          <dd>{{ count(visitors.total) }}</dd>
        </div>
        <div>
          <dt>Last 24 hours</dt>
          <dd>{{ count(visitors.lastDay) }}</dd>
        </div>
      </dl>
      @if (visitors.recent.length) {
        <ol class="visitor-list">
          @for (visitor of visitors.recent; track $index) {
            <li>
              <div class="visitor-line">
                <span class="visitor-address">{{ visitor.address }}</span>
                <span class="visitor-age">{{ ago(visitor.lastSeen, visitors.generatedAt) }}</span>
              </div>
              <div class="visitor-line visitor-client">
                <span>{{ visitor.client }}</span>
                @if (visitor.bot) {
                  <span class="chip">bot</span>
                }
                <span class="visitor-visits" title="Page loads from this address">
                  ×{{ count(visitor.visits) }}
                </span>
              </div>
            </li>
          }
        </ol>
      } @else {
        <p class="visitor-empty">No visitors yet.</p>
      }
      <p class="visitor-note">
        Bots and the owner are not counted. Addresses are kept for 30 days after the last visit.
      </p>
    } @else {
      <p class="visitor-empty" role="status">
        {{ store.unavailable() ? 'Visitors are temporarily unavailable.' : 'Loading visitors…' }}
      </p>
    }
  `,
})
export class VisitorsPanel {
  protected readonly store = inject(VisitorsStore);
  protected readonly ago = ago;
  protected readonly count = visitorCount;
}
