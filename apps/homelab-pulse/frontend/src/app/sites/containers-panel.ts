import { ChangeDetectionStrategy, Component, computed, inject, input } from '@angular/core';
import { bytes } from '../pulse/readings';
import { SiteContainer } from './sites-contracts';
import { formatSpan } from './sites';
import { SitesStore } from './sites-store';
import { SparkLine, evenPoints } from './spark-line';

/** "0.3%", "12%", of one processor core. */
export function corePercent(cores: number | null): string | null {
  if (cores === null || !Number.isFinite(cores) || cores < 0) return null;
  const percent = cores * 100;
  if (percent > 0 && percent < 0.1) return '<0.1%';
  return `${percent < 9.95 ? Number(percent.toFixed(1)) : Math.round(percent)}%`;
}

/** The memory in use in words, and as a share where there is a limit to compare it with. */
export function memoryUse(
  used: number | null,
  limit: number | null,
): { text: string; percent: number | null } | null {
  if (used === null) return null;
  if (!limit) return { text: `${bytes(used)}, no limit`, percent: null };
  return {
    text: `${bytes(used)} of ${bytes(limit)}`,
    percent: Math.min(100, (100 * used) / limit),
  };
}

@Component({
  selector: 'app-containers-panel',
  imports: [SparkLine],
  host: { class: 'panel' },
  templateUrl: './containers-panel.html',
  styleUrl: './containers-panel.scss',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class ContainersPanel {
  private readonly store = inject(SitesStore);
  readonly containers = input.required<readonly SiteContainer[]>();

  protected readonly rows = computed(() =>
    this.containers().map((box) => {
      const running = box.state === 'running';
      const unknown = box.state === 'unknown';
      const restarts = box.restarts
        ? `, restarted ${box.restarts} ${box.restarts === 1 ? 'time' : 'times'}`
        : '';
      const since = box.startedAt ? ` for ${formatSpan(this.store.elapsed(box.startedAt))}` : '';
      return {
        name: box.name,
        version: box.version,
        stopped: !running && !unknown,
        life: unknown ? 'no reading now' : `${running ? `running${since}` : box.state}${restarts}`,
        memory: memoryUse(box.memoryUsedBytes, box.memoryLimitBytes),
        cpu: corePercent(box.cpuCores),
        line: evenPoints(box.cpuLine),
      };
    }),
  );
}
