import { DatePipe } from '@angular/common';
import { ChangeDetectionStrategy, Component, computed, input } from '@angular/core';
import { Services } from './contracts';
import { eventTitle, releaseLog } from './applications';

@Component({
  selector: 'app-release-log',
  imports: [DatePipe],
  host: { class: 'panel' },
  changeDetection: ChangeDetectionStrategy.OnPush,
  template: `
    <h2>Release log</h2>
    <p class="release-rule">Only signed commits that pass CI go live.</p>
    @if (events().length) {
      <ol class="release-list">
        @for (item of events(); track item.application + item.at + item.event + item.commit) {
          <li>
            <span class="release-mark" [class.ok]="item.event === 'deployed'" aria-hidden="true">{{
              item.event === 'deployed' ? '✓' : '!'
            }}</span>
            <span>
              <strong>{{ item.application }} {{ title(item) }}</strong>
              <small
                ><code>{{ item.commit }}</code> · {{ item.at | date: 'd MMM, HH:mm' }}</small
              >
            </span>
          </li>
        }
      </ol>
    } @else {
      <p class="empty">{{ empty() }}</p>
    }
  `,
})
export class ReleaseLog {
  readonly services = input<Services | undefined>();
  protected readonly events = computed(() => releaseLog(this.services(), 6));
  protected readonly title = eventTitle;
  /** Says there is no release only when a release reading is there to say so. */
  protected readonly empty = computed(() =>
    this.services()?.nodes.some((node) =>
      (node.releases ?? []).some((reading) => reading.status === 'available'),
    )
      ? 'No releases recorded yet.'
      : 'Waiting for release readings.',
  );
}
