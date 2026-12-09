import { DatePipe } from '@angular/common';
import {
  ChangeDetectionStrategy,
  Component,
  ElementRef,
  computed,
  inject,
  signal,
} from '@angular/core';
import { ApplicationHistory, ApplicationNodeHistory, Window, windows } from './contracts';
import {
  chartHeight,
  chartWidth,
  everythingElse,
  latestComplete,
  memoryCeiling,
  memoryShape,
} from './applications';
import { bytes, pulseResource } from './readings';

interface Series {
  name: string;
  style: string;
  value: number | null;
}

function chartFor(node: ApplicationNodeHistory) {
  const latest = latestComplete(node.points);
  const total = [...node.points]
    .reverse()
    .find((point) => point.memoryTotalBytes)?.memoryTotalBytes;
  const series = (point: (typeof node.points)[number] | null): Series[] => [
    ...node.applications.map((name, index) => ({
      name,
      style: `series-${index % 8}`,
      value: point?.applicationMemoryBytes[index] ?? null,
    })),
    {
      name: 'everything else',
      style: 'series-other',
      value: point ? everythingElse(point) : null,
    },
  ];
  const ceiling = memoryCeiling(node.points);
  return {
    alias: node.alias,
    points: node.points,
    total: total ?? null,
    ceiling,
    shape: memoryShape(node.points, node.applications.length, ceiling ?? 1),
    legend: series(latest),
    series,
    rows: node.points
      .filter((point) => point.memoryUsedBytes != null)
      .reverse()
      .map((point) => ({
        at: point.startedAt,
        used: point.memoryUsedBytes,
        values: series(point),
      })),
    hasValues: node.points.some((point) => point.memoryUsedBytes != null),
  };
}

@Component({
  selector: 'app-memory-chart',
  imports: [DatePipe],
  host: { class: 'panel', '(document:pointerdown)': 'dismiss($event)' },
  changeDetection: ChangeDetectionStrategy.OnPush,
  template: `
    <div class="panel-heading">
      <div>
        <h2>Memory by application</h2>
        <p>RAM per application; the line is all memory in use{{ hosts() }}.</p>
      </div>
      <div class="segments" role="group" aria-label="Memory history window">
        @for (window of windows; track window) {
          <button
            type="button"
            [attr.aria-pressed]="selected() === window"
            (click)="select(window)"
          >
            {{ window }}
          </button>
        }
      </div>
    </div>
    @for (chart of charts(); track chart.alias) {
      @if (chart.hasValues) {
        <div class="chart memory">
          <span class="chart-scale memory-scale" aria-hidden="true">
            <span>{{ size(chart.ceiling) }}</span>
            <span>{{ size(chart.ceiling && chart.ceiling / 2) }}</span>
            <span>0</span>
          </span>
          <div class="chart-area">
            <div
              class="plot"
              tabindex="0"
              role="img"
              [attr.aria-label]="'Memory by application on ' + chart.alias"
              (pointerdown)="point($event, chart.points.length)"
              (pointermove)="point($event, chart.points.length)"
              (pointerleave)="leave($event)"
              (pointercancel)="hovered.set(null)"
              (keydown.arrowleft)="step(-1, chart.points.length, $event)"
              (keydown.arrowright)="step(1, chart.points.length, $event)"
              (blur)="hovered.set(null)"
            >
              <svg [attr.viewBox]="viewBox" preserveAspectRatio="none" aria-hidden="true">
                <path class="grid-line" [attr.d]="grid" />
                @for (band of chart.shape.bands; track $index) {
                  <path
                    class="band"
                    [class]="'band ' + chart.legend[$index].style"
                    [attr.d]="band"
                  />
                }
                <path class="used-line" [attr.d]="chart.shape.used" />
              </svg>
              @if (hovered() !== null && chart.points[hovered()!]; as at) {
                <span class="crosshair" [style.left.%]="position(chart.points.length)"></span>
                <div
                  class="chart-tooltip"
                  [class.flip]="position(chart.points.length) > 55"
                  [style.--at]="position(chart.points.length) + '%'"
                >
                  <strong>{{ at.startedAt | date: 'd MMM, HH:mm' }}</strong>
                  <ul>
                    @for (item of chart.series(at); track item.name) {
                      <li>
                        <span class="swatch" [class]="'swatch ' + item.style"></span>{{ item.name
                        }}<b>{{ size(item.value) }}</b>
                      </li>
                    }
                    <li class="total">
                      all used<b>{{ size(at.memoryUsedBytes) }}</b>
                    </li>
                  </ul>
                </div>
              }
            </div>
            <div class="chart-axis" aria-hidden="true">
              <span>{{ chart.points[0]?.startedAt | date: axisFormat() }}</span>
              <span>{{ chart.points.at(-1)?.endedAt | date: axisFormat() }}</span>
            </div>
          </div>
        </div>
        <ul class="chart-legend memory-legend">
          @for (item of chart.legend; track item.name) {
            <li>
              <span class="swatch" [class]="'swatch ' + item.style"></span>{{ item.name }}
              <b>{{ size(item.value) }}</b>
            </li>
          }
        </ul>
        <details class="chart-table">
          <summary>Show as a table</summary>
          <div>
            <table>
              <thead>
                <tr>
                  <th scope="col">Time</th>
                  @for (item of chart.legend; track item.name) {
                    <th scope="col">{{ item.name }}</th>
                  }
                  <th scope="col">all used</th>
                </tr>
              </thead>
              <tbody>
                @for (row of chart.rows; track row.at) {
                  <tr>
                    <th scope="row">{{ row.at | date: 'd MMM, HH:mm' }}</th>
                    @for (item of row.values; track item.name) {
                      <td>{{ size(item.value) }}</td>
                    }
                    <td>{{ size(row.used) }}</td>
                  </tr>
                }
              </tbody>
            </table>
          </div>
        </details>
      } @else {
        <p class="empty-chart">No readings in this window.</p>
      }
    } @empty {
      <p class="empty-chart">{{ empty() }}</p>
    }
  `,
})
export class MemoryChart {
  private readonly element = inject<ElementRef<HTMLElement>>(ElementRef);
  protected readonly windows = windows;
  protected readonly selected = signal<Window>('24h');
  protected readonly hovered = signal<number | null>(null);
  private readonly history = pulseResource<ApplicationHistory>(
    () => `/api/v1/history/applications/${this.selected()}.json`,
  );
  protected readonly charts = computed(() =>
    this.history.hasValue() ? this.history.value().history.nodes.map(chartFor) : [],
  );
  protected readonly hosts = computed(() => {
    const names = this.charts().map((chart) => `${chart.alias}, of ${bytes(chart.total)}`);
    return names.length ? ` on ${names.join('; ')}` : '';
  });
  protected readonly empty = computed(() =>
    this.history.isLoading()
      ? 'Loading history…'
      : this.history.error()
        ? 'History is temporarily unavailable.'
        : 'No application history to show.',
  );
  protected readonly axisFormat = computed(
    () => ({ '1h': 'HH:mm', '24h': 'd MMM, HH:mm', '7d': 'd MMM' })[this.selected()],
  );
  protected readonly viewBox = `0 0 ${chartWidth} ${chartHeight}`;
  protected readonly grid = `M0 0H${chartWidth}M0 ${chartHeight / 2}H${chartWidth}M0 ${chartHeight}H${chartWidth}`;
  protected readonly size = bytes;

  protected select(window: Window): void {
    this.selected.set(window);
    this.hovered.set(null);
  }

  protected point(event: PointerEvent, count: number): void {
    const box = (event.currentTarget as HTMLElement).getBoundingClientRect();
    const index = Math.floor(((event.clientX - box.left) / box.width) * count);
    this.hovered.set(Math.min(count - 1, Math.max(0, index)));
  }

  // A tap keeps its tooltip until a press elsewhere; a mouse takes it along.
  protected leave(event: PointerEvent): void {
    if (event.pointerType === 'mouse') this.hovered.set(null);
  }

  // A finger leaves no pointer behind to close the tooltip with, and may not focus the plot.
  protected dismiss(event: Event): void {
    const plot = (event.target as Element | null)?.closest?.('.plot');
    if (!plot || !this.element.nativeElement.contains(plot)) this.hovered.set(null);
  }

  protected step(by: number, count: number, event: Event): void {
    event.preventDefault();
    const current = this.hovered() ?? count;
    this.hovered.set(Math.min(count - 1, Math.max(0, current + by)));
  }

  protected position(count: number): number {
    return (((this.hovered() ?? 0) + 0.5) / count) * 100;
  }
}
