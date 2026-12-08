import {
  ApplicationHistoryPoint,
  ApplicationMetrics,
  ReleaseEvent,
  ReleaseMetrics,
  ServiceReading,
  Services,
} from './contracts';
import { needsAttention, readingStatus } from './readings';

export interface ApplicationRow {
  node: string;
  reading: ServiceReading;
  metrics: ApplicationMetrics | null;
  release: ReleaseMetrics | null;
}

/** One row per published application, with the release of the same name on its node. */
export function applicationRows(snapshot: Services | undefined): ApplicationRow[] {
  return (
    snapshot?.nodes.flatMap((node) =>
      (node.applications ?? []).map((reading) => ({
        node: node.alias,
        reading,
        metrics: reading.metrics as unknown as ApplicationMetrics | null,
        release: ((node.releases ?? []).find((item) => item.alias === reading.alias)?.metrics ??
          null) as unknown as ReleaseMetrics | null,
      })),
    ) ?? []
  );
}

/** "5/5 up", "Down", or why there is no count. */
export function applicationState({ reading, metrics }: ApplicationRow): {
  text: string;
  good: boolean;
  warn: boolean;
} {
  if (reading.status !== 'available' || !metrics || metrics.runningContainers == null) {
    return { text: readingStatus(reading.status), good: false, warn: false };
  }
  const paused = metrics.pausedContainers ?? 0;
  const running = metrics.runningContainers;
  const text =
    running + paused === 0
      ? 'Down'
      : `${running}/${metrics.expectedContainers} up${paused ? ` · ${paused} paused` : ''}`;
  const complete = running + paused >= metrics.expectedContainers;
  const unwell = needsAttention(reading.signals) || (metrics.unhealthyContainers ?? 0) > 0;
  return { text, good: complete && !unwell, warn: !complete || unwell };
}

/** What the deployer is doing besides running the current release; nothing when it is. */
export function releaseNote(release: ReleaseMetrics | null): string | null {
  const commit = release?.candidate ?? '';
  const notes: Record<string, string> = {
    deploying: `deploying ${commit}`,
    waiting: `waiting for CI on ${commit}`,
    'ci-failed': `CI failed for ${commit}`,
    refused: `refused ${commit}`,
    'rolled-back': `rolled back ${commit}`,
    'rollback-failed': `rollback check failed after ${commit}`,
    'auth-failed': 'no access to GitHub',
  };
  const note = release?.state ? notes[release.state] : undefined;
  return note?.trim() ?? null;
}

export interface LoggedRelease extends ReleaseEvent {
  application: string;
}

export function releaseLog(snapshot: Services | undefined, limit: number): LoggedRelease[] {
  return (
    snapshot?.nodes.flatMap((node) =>
      (node.releases ?? []).flatMap((reading) =>
        ((reading.metrics as unknown as ReleaseMetrics | null)?.events ?? []).map((event) => ({
          ...event,
          application: reading.alias,
        })),
      ),
    ) ?? []
  )
    .sort((first, second) => second.at.localeCompare(first.at))
    .slice(0, limit);
}

export function eventTitle({ event, reason }: ReleaseEvent): string {
  const reasons: Record<string, string> = {
    unsigned: 'unsigned',
    'untrusted-key': 'unknown signer',
    'not-descendant': 'rewritten history',
  };
  const titles: Record<string, string> = {
    deployed: 'released',
    refused: reason ? `refused: ${reasons[reason] ?? reason}` : 'refused',
    'ci-failed': 'CI failed',
    'rolled-back': 'rolled back',
    'rollback-failed': 'rollback check failed',
  };
  return titles[event] ?? event;
}

export const chartWidth = 800;
export const chartHeight = 160;

export interface MemoryShape {
  /** One filled band per application, in the history's order, then everything else. */
  bands: string[];
  /** All used memory, drawn also where the applications have no reading yet. */
  used: string;
}

/** A bucket stacks only when every application and the host's used memory are known. */
export function complete(point: ApplicationHistoryPoint): boolean {
  return (
    point.memoryUsedBytes != null &&
    !!point.memoryTotalBytes &&
    point.applicationMemoryBytes.every((value) => value != null)
  );
}

/** The newest bucket that stacks, unless the last two with any reading do not. */
export function latestComplete(
  points: readonly ApplicationHistoryPoint[],
): ApplicationHistoryPoint | null {
  const recent = points.filter((point) => point.memoryUsedBytes != null).slice(-2);
  return recent.reverse().find(complete) ?? null;
}

/** Memory in use outside the applications: the system and the host’s own services. */
export function everythingElse(point: ApplicationHistoryPoint): number | null {
  if (!complete(point)) return null;
  const applications = point.applicationMemoryBytes.reduce<number>((sum, v) => sum + v!, 0);
  return Math.max(0, point.memoryUsedBytes! - applications);
}

/**
 * The top of the y axis: the next whole GiB above the most memory in use in the window, and
 * never above the host's total. The whole total would leave the applications as hairlines.
 */
export function memoryCeiling(points: readonly ApplicationHistoryPoint[]): number | null {
  const gib = 1024 ** 3;
  const used = Math.max(0, ...points.map((point) => point.memoryUsedBytes ?? 0));
  const total = Math.max(0, ...points.map((point) => point.memoryTotalBytes ?? 0));
  return total ? Math.min(total, Math.max(1, Math.ceil(used / gib)) * gib) : null;
}

export function memoryShape(
  points: readonly ApplicationHistoryPoint[],
  applications: number,
  ceiling: number,
): MemoryShape {
  const width = chartWidth / Math.max(1, points.length);
  const middle = (index: number) => (index + 0.5) * width;
  const height = (value: number) =>
    Math.round((chartHeight - chartHeight * Math.min(1, value / ceiling)) * 10) / 10;
  // tops[k][i]: the top of band k in bucket i, for the complete buckets only.
  const tops = points.map((point) => {
    if (!complete(point)) return null;
    let sum = 0;
    return [...point.applicationMemoryBytes, everythingElse(point)].map((value) => (sum += value!));
  });

  const bands = Array.from({ length: applications + 1 }, (_, band) => {
    const shapes: string[] = [];
    for (let start = 0; start < points.length; start++) {
      if (!tops[start]) continue;
      let end = start;
      while (end + 1 < points.length && tops[end + 1]) end++;
      const edge = (level: number) => {
        const line = [];
        for (let i = start; i <= end; i++) {
          const y = height(level < 0 ? 0 : tops[i]![level]);
          if (i === start) line.push([start * width, y]);
          line.push([middle(i), y]);
          if (i === end) line.push([(end + 1) * width, y]);
        }
        return line;
      };
      const outline = [...edge(band), ...edge(band - 1).reverse()];
      shapes.push(`M${outline.map(([x, y]) => `${Math.round(x * 10) / 10},${y}`).join(' L')} Z`);
      start = end;
    }
    return shapes.join(' ');
  });

  let continues = false;
  const used: string[] = [];
  for (const [index, point] of points.entries()) {
    if (point.memoryUsedBytes == null || !point.memoryTotalBytes) {
      continues = false;
      continue;
    }
    const y = height(point.memoryUsedBytes);
    used.push(`${continues ? 'L' : 'M'}${Math.round(middle(index) * 10) / 10},${y}l0.01,0`);
    continues = true;
  }
  return { bands, used: used.join(' ') };
}
