import { formatDate } from '@angular/common';
import { ServiceKind, ServiceMetric, ServiceReading } from './contracts';
import { bytes } from './readings';

type Metrics = ServiceReading['metrics'];

const MAX_FACTS = 4;

function number(metrics: Metrics, field: string): number | null {
  const value = metrics?.[field];
  return typeof value === 'number' ? value : null;
}

function text(metrics: Metrics, field: string): string | null {
  const value = metrics?.[field];
  return typeof value === 'string' && value ? value : null;
}

function flag(metrics: Metrics, field: string): boolean | null {
  const value = metrics?.[field];
  return typeof value === 'boolean' ? value : null;
}

/** A group of named values, such as a container's `usage`. */
function group(metrics: Metrics, field: string): Metrics {
  const value = metrics?.[field];
  return value && typeof value === 'object' && !Array.isArray(value)
    ? (value as Record<string, ServiceMetric>)
    : null;
}

function count(metrics: Metrics, field: string, singular: string, plural = `${singular}s`) {
  const value = number(metrics, field);
  return value == null ? null : `${value} ${value === 1 ? singular : plural}`;
}

function size(metrics: Metrics, field: string, suffix = ''): string | null {
  const value = number(metrics, field);
  return value == null ? null : `${bytes(value)}${suffix}`;
}

function rate(metrics: Metrics, field: string, unit: string): string | null {
  const value = number(metrics, field);
  return value == null ? null : `${Number(value.toFixed(1))} ${unit}`;
}

function cores(metrics: Metrics, field: string): string | null {
  const value = number(metrics, field);
  return value == null ? null : `${value > 0 && value < 0.01 ? '<0.01' : value.toFixed(2)} cores`;
}

function when(metrics: Metrics, field: string, form: string, prefix = ''): string | null {
  const value = text(metrics, field);
  return value ? `${prefix}${formatDate(value, form, 'en-US')}` : null;
}

/**
 * What a machine's list of services says about one reading: the few values that tell what it
 * is doing, in words, never more than four. The Services page has every value.
 */
export function serviceFacts(kind: ServiceKind, metrics: Metrics): string[] {
  const facts = ((): (string | null)[] => {
    switch (kind) {
      case 'postgresql': {
        const replica = flag(metrics, 'inRecovery');
        return [
          replica == null ? null : replica ? 'Replica' : 'Primary',
          size(metrics, 'databaseBytes'),
          count(metrics, 'connectedBackends', 'connection'),
          rate(metrics, 'transactionsPerSecond', 'tx/s'),
        ];
      }
      case 'redis':
        return [
          size(metrics, 'usedMemoryBytes', ' in memory'),
          count(metrics, 'connectedClients', 'client'),
          rate(metrics, 'operationsPerSecond', 'ops/s'),
        ];
      case 'rabbitmq':
        return [count(metrics, 'messages', 'message'), count(metrics, 'consumers', 'consumer')];
      case 'sqlite':
        return [size(metrics, 'totalBytes')];
      case 'gitea': {
        const latency = number(metrics, 'responseTimeMs');
        return [
          latency == null ? null : `${latency} ms`,
          flag(metrics, 'databaseHealthy') === false ? 'database unhealthy' : null,
          flag(metrics, 'cacheHealthy') === false ? 'cache unhealthy' : null,
        ];
      }
      case 'giteaActions': {
        const active = number(metrics, 'activeRunners');
        const online = (active ?? 0) + (number(metrics, 'idleRunners') ?? 0);
        return [
          count(metrics, 'runningJobs', 'job running', 'jobs running'),
          count(metrics, 'waitingJobs', 'job waiting', 'jobs waiting'),
          active == null ? null : `${online} ${online === 1 ? 'runner' : 'runners'} online`,
        ];
      }
      case 'nginx':
        return [
          count(metrics, 'activeConnections', 'connection'),
          rate(metrics, 'requestsPerSecond', 'req/s'),
        ];
      case 'nginxAccess': {
        const errors = number(metrics, 'serverErrorPercent');
        return [
          count(metrics, 'requests', 'request'),
          errors == null ? null : `${Number(errors.toFixed(1))}% errors`,
        ];
      }
      case 'tls':
        return [when(metrics, 'expiresAt', 'd MMM yyyy', 'expires ')];
      case 'dockerWorkloads': {
        const restarts = number(metrics, 'restartCount');
        return [
          text(metrics, 'state'),
          text(metrics, 'health'),
          size(group(metrics, 'usage'), 'memoryUsageBytes'),
          restarts ? count(metrics, 'restartCount', 'restart') : null,
        ];
      }
      case 'dockerVolumes':
        return [size(metrics, 'usedBytes', ' used')];
      case 'applications': {
        const running = number(metrics, 'runningContainers');
        const paused = number(metrics, 'pausedContainers') ?? 0;
        const expected = number(metrics, 'expectedContainers');
        return [
          running == null || expected == null
            ? null
            : running + paused === 0
              ? 'Down'
              : `${running}/${expected} up${paused ? ` · ${paused} paused` : ''}`,
          size(metrics, 'memoryUsageBytes'),
          cores(metrics, 'cpuUsageCores'),
        ];
      }
      case 'releases':
        return [text(metrics, 'commit'), when(metrics, 'releasedAt', 'd MMM, HH:mm', 'since ')];
    }
  })();
  return facts.filter((fact): fact is string => fact !== null).slice(0, MAX_FACTS);
}
