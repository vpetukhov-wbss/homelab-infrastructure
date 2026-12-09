import { formatDate } from '@angular/common';
import { httpResource } from '@angular/common/http';
import { DestroyRef, inject } from '@angular/core';
import { takeUntilDestroyed } from '@angular/core/rxjs-interop';
import { interval } from 'rxjs';
import {
  HealthSignal,
  NodeOverview,
  ServiceKind,
  ServiceMetric,
  ServiceStatus,
  Services,
  ServiceValue,
  serviceKinds,
} from './contracts';

export const repository = 'https://github.com/vpetukhov-wbss/homelab-infrastructure';

export function pulseResource<T>(url: () => string | undefined) {
  const ref = httpResource<T>(() => {
    const address = url();
    return address ? { url: address, cache: 'no-store' } : undefined;
  });
  interval(15000)
    .pipe(takeUntilDestroyed(inject(DestroyRef)))
    .subscribe(() => ref.reload());
  return ref;
}

export const labels: Record<ServiceKind, string> = {
  postgresql: 'PostgreSQL',
  redis: 'Redis',
  rabbitmq: 'RabbitMQ',
  sqlite: 'SQLite',
  gitea: 'Gitea',
  giteaActions: 'Gitea Actions',
  nginx: 'NGINX',
  nginxAccess: 'NGINX access',
  tls: 'TLS',
  dockerWorkloads: 'Docker workloads',
  dockerVolumes: 'Docker volumes',
  applications: 'Application',
  releases: 'Release',
};

export const serviceIcons: Record<ServiceKind, string> = {
  postgresql: '4b0a2',
  redis: '34134',
  rabbitmq: 'fb655',
  sqlite: '4b0a2',
  gitea: '193af',
  giteaActions: 'd19c4',
  nginx: '9dc52',
  nginxAccess: '9dc52',
  tls: 'cee2e',
  dockerWorkloads: 'fb655',
  dockerVolumes: '38b39',
  applications: 'fb655',
  releases: 'd19c4',
};

/** What a row calls one reading (singular); `labels` names a whole kind, as in "Docker workloads". */
export const kindNames: Record<ServiceKind, string> = {
  postgresql: 'PostgreSQL',
  redis: 'Redis',
  rabbitmq: 'RabbitMQ',
  sqlite: 'SQLite database',
  gitea: 'Gitea',
  giteaActions: 'Gitea Actions',
  nginx: 'NGINX',
  nginxAccess: 'NGINX access log',
  tls: 'TLS certificate',
  dockerWorkloads: 'Container',
  dockerVolumes: 'Docker volume',
  applications: 'Application',
  releases: 'Release',
};

/** The sections of the Services page, and of a machine's own list of services. */
export const serviceGroups: readonly {
  id: string;
  title: string;
  kinds: readonly ServiceKind[];
}[] = [
  { id: 'applications', title: 'Applications and releases', kinds: ['applications', 'releases'] },
  {
    id: 'databases',
    title: 'Databases and queues',
    kinds: ['postgresql', 'redis', 'rabbitmq', 'sqlite'],
  },
  { id: 'ci', title: 'Git and CI/CD', kinds: ['gitea', 'giteaActions'] },
  { id: 'proxy', title: 'NGINX and TLS', kinds: ['nginx', 'nginxAccess', 'tls'] },
  { id: 'docker', title: 'Docker', kinds: ['dockerWorkloads', 'dockerVolumes'] },
];

export function serviceRows(snapshot: Services | undefined) {
  return (
    snapshot?.nodes.flatMap((node) =>
      serviceKinds.flatMap((kind) =>
        // A receiver one release behind (a rollback) does not send the newer kinds.
        (node[kind] ?? []).map((reading) => ({
          ...reading,
          node: node.alias,
          kind,
          label: labels[kind],
          icon: serviceIcons[kind],
        })),
      ),
    ) ?? []
  );
}

/** The chip of a service: green when it answers and asks for nothing, amber when it asks. */
export function serviceChip(reading: { status: ServiceStatus; signals: readonly HealthSignal[] }): {
  text: string;
  good: boolean;
  warn: boolean;
} {
  const available = reading.status === 'available';
  const asks = available && needsAttention(reading.signals);
  return {
    text: asks ? 'Needs attention' : readingStatus(reading.status),
    good: available && !asks,
    warn: asks,
  };
}

/** "connectedBackends" as "Connected backends". */
export function fieldLabel(field: string): string {
  return field
    .replace(/([a-z])([A-Z])/g, '$1 $2')
    .replace(/^./, (initial) => initial.toUpperCase());
}

/** One reading as text: sizes, times, roles and counts each in their own form. */
export function formatServiceValue(field: string, value: ServiceValue): string {
  if (field.endsWith('At') && typeof value === 'string')
    return formatDate(value, 'd MMM, HH:mm', 'en-US');
  if (field === 'inRecovery' && typeof value === 'boolean') return value ? 'Replica' : 'Primary';
  if (field.endsWith('Bytes') && typeof value === 'number') return bytes(value);
  if (value == null) return '—';
  if (typeof value === 'number')
    return new Intl.NumberFormat('en', { maximumFractionDigits: 2 }).format(value);
  if (typeof value === 'boolean') return value ? 'Yes' : 'No';
  return value;
}

function isServiceValue(value: unknown): value is ServiceValue {
  return value === null || ['string', 'number', 'boolean'].includes(typeof value);
}

/**
 * The readings a service card shows, in the receiver's order. A group of named values,
 * such as a container's `usage`, is shown as its own readings; its `status` only when the
 * group is not available. Lists are left out.
 */
export function serviceReadings(
  metrics: Record<string, ServiceMetric> | null,
): [string, ServiceValue][] {
  const readings: [string, ServiceValue][] = [];
  for (const [field, value] of Object.entries(metrics ?? {})) {
    if (isServiceValue(value)) {
      readings.push([field, value]);
    } else if (!Array.isArray(value)) {
      for (const [inner, innerValue] of Object.entries(value)) {
        if (inner === 'status') {
          if (innerValue !== 'available') readings.push([field, String(innerValue)]);
        } else if (isServiceValue(innerValue)) {
          readings.push([inner, innerValue]);
        }
      }
    }
  }
  return readings;
}

export function ratio(
  used: number | null | undefined,
  total: number | null | undefined,
): number | null {
  return used == null || total == null || total <= 0 ? null : (100 * used) / total;
}

export function percent(value: number | null | undefined): string {
  return value == null ? '—' : `${Math.round(value)}%`;
}

export function temperature(value: number | null | undefined): string {
  return value == null ? '—' : `${Math.round(value)} °C`;
}

export function bytes(value: number | null | undefined): string {
  if (value == null) return '—';
  const precision = value >= 1024 ** 4 ? 2 : 1;
  const unit = ['B', 'KiB', 'MiB', 'GiB', 'TiB'][
    Math.min(4, Math.max(0, Math.floor(Math.log(value || 1) / Math.log(1024))))
  ];
  const power = ['B', 'KiB', 'MiB', 'GiB', 'TiB'].indexOf(unit);
  return `${Number((value / 1024 ** power).toFixed(precision))} ${unit}`;
}

export function readingStatus(status: ServiceStatus): string {
  return {
    available: 'Still ticking',
    stale: 'Ghosted us',
    unknown: 'Waiting on a reading',
    unavailable: 'Unavailable',
  }[status];
}

const messages: Record<string, string> = {
  'node.ghosted_us': 'This node ghosted us.',
  'service.ghosted_us': 'This service ghosted us.',
  'cpu.doing_overtime': 'CPU’s doing overtime.',
  'temperature.getting_hot': 'It’s getting hot in here.',
  'memory.getting_crowded': 'RAM’s getting crowded.',
  'disk.getting_crowded': 'Dude, the disk’s getting crowded.',
  'postgres.traffic_jam': 'Postgres has a traffic jam.',
  'redis.kicking_keys_out': 'Redis is kicking keys out.',
  'rabbit.queue_growing': 'The queue is growing.',
  'nginx.proxy_busy': 'The proxy’s getting busy.',
  'gitea.check_failed': 'The Git service check failed.',
  'gitea.feeling_slow': 'Git’s taking its sweet time.',
  'ci.queue_growing': 'The queue’s growing a beard.',
  'docker.workload_unhealthy': 'One container woke up grumpy.',
  'tls.expiring_soon': 'The TLS certificate is expiring soon.',
  'service.check_failed': 'The service check failed.',
  'application.down': 'This app is down.',
  'application.degraded': 'Part of this app is missing or unwell.',
  'release.rollback_failed': 'The check after a rollback failed.',
  'release.rolled_back': 'A release was rolled back.',
  'release.ci_failed': 'CI said no to the newest commit.',
  'release.auth_failed': 'The deployer lost access to GitHub.',
  'release.refused': 'A commit was refused before going live.',
  'release.not_checked': 'The deployer has not looked for releases lately.',
};

export function signalTitle(signal: HealthSignal): string {
  return messages[signal.messageKey] ?? 'Health signal';
}

export function signalReading(signal: HealthSignal): string {
  const unit =
    signal.unit === 'celsius'
      ? ' °C'
      : signal.unit === '%'
        ? '%'
        : signal.unit
          ? ` ${signal.unit}`
          : '';
  const value = signal.value == null ? '' : `${signal.value}${unit}`;
  const threshold = signal.threshold == null ? '' : `Alert at ${signal.threshold}${unit}`;
  return [value, threshold].filter(Boolean).join(' · ');
}

const severities: Record<string, number> = { critical: 0, warning: 1, info: 2 };

/** An `info` signal tells something without asking for anyone, as a refused commit does. */
export function needsAttention(signals: readonly HealthSignal[]): boolean {
  return signals.some((signal) => signal.severity !== 'info');
}

/** Every published signal, the most severe first. */
export function signalFlags(
  nodes: readonly NodeOverview[],
  services: ReturnType<typeof serviceRows>,
) {
  return [
    ...nodes.flatMap((n) =>
      n.signals.map((signal) => ({
        label: n.alias,
        kind: 'node',
        target: ['/machines', n.alias],
        signal,
      })),
    ),
    ...services.flatMap((r) =>
      r.signals.map((signal) => ({
        // An application and its release share a name.
        label: r.kind === 'releases' ? `${r.alias} release` : r.alias,
        kind: r.kind,
        target: ['/services'],
        signal,
      })),
    ),
  ].sort((a, b) => (severities[a.signal.severity] ?? 3) - (severities[b.signal.severity] ?? 3));
}

export function diskUsed(available: number | null, total: number | null): string {
  return percent(available == null || total == null ? null : ratio(total - available, total));
}
