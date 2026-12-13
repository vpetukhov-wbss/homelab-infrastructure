export type ReadingStatus = 'available' | 'stale' | 'unavailable';
export type ServiceStatus = ReadingStatus | 'unknown';
export type Window = '1h' | '24h' | '7d';
export const windows: readonly Window[] = ['1h', '24h', '7d'];

export interface HealthSignal {
  severity: string;
  messageKey: string;
  value: number | null;
  unit: string | null;
  threshold: number | null;
  window: string | null;
}

export interface Metrics {
  cpuUsagePercent: number | null;
  memoryUsedBytes: number | null;
  memoryTotalBytes: number | null;
  swapUsedBytes: number | null;
  swapTotalBytes: number | null;
  diskAvailableBytes: number | null;
  diskTotalBytes: number | null;
  networkRxBytesPerSecond: number | null;
  networkTxBytesPerSecond: number | null;
  temperatureCelsius: number | null;
}

interface Snapshot {
  schemaVersion: number;
  generatedAt: string;
}

export interface Reading {
  status: ReadingStatus;
  observedAt: string | null;
}

export interface NodeOverview extends Reading {
  alias: string;
  metrics: Metrics;
  signals: HealthSignal[];
}

export interface Overview extends Snapshot {
  revision: number;
  nodes: NodeOverview[];
}

export interface HistoryPoint {
  startedAt: string;
  endedAt: string;
  cpuUsagePercent: number | null;
  memoryUsedBytes: number | null;
  memoryTotalBytes: number | null;
}

export interface FleetPoint extends HistoryPoint {
  nodes: (Omit<Reading, 'status'> & { alias: string; status: 'available' | 'missing' })[];
}

export interface FleetHistory extends Snapshot {
  history: { window: Window; resolutionSeconds: number; points: FleetPoint[] };
}

export const serviceKinds = [
  'postgresql',
  'redis',
  'rabbitmq',
  'sqlite',
  'gitea',
  'giteaActions',
  'nginx',
  'nginxAccess',
  'tls',
  'dockerWorkloads',
  'dockerVolumes',
  'applications',
  'releases',
] as const;
export type ServiceKind = (typeof serviceKinds)[number];
export type ServiceValue = string | number | boolean | null;
/** A metric is a value, a list (not shown on the card), or one level of named values. */
export type ServiceMetric = ServiceValue | unknown[] | { readonly [field: string]: unknown };

export interface ServiceReading extends Omit<Reading, 'status'> {
  status: ServiceStatus;
  alias: string;
  metrics: Record<string, ServiceMetric> | null;
  signals: HealthSignal[];
}

export interface Services extends Snapshot {
  nodes: ({ alias: string } & Record<ServiceKind, ServiceReading[]>)[];
}

export interface ApplicationMetrics {
  expectedContainers: number;
  containers: number | null;
  runningContainers: number | null;
  pausedContainers: number | null;
  unhealthyContainers: number | null;
  restartCount: number | null;
  memoryUsageBytes: number | null;
  cpuUsageCores: number | null;
}

export interface ReleaseEvent {
  at: string;
  event: string;
  commit: string;
  reason: string | null;
}

/** `state` and failed events are published only where the receiver's catalog allows them. */
export interface ReleaseMetrics {
  commit: string | null;
  releasedAt: string | null;
  checkedAt: string | null;
  state: string | null;
  candidate: string | null;
  events: ReleaseEvent[];
}

/** What a pipeline is doing now; the receiver leaves it null when nothing fresh is known. */
export type PipelineActivity = 'idle' | 'queued' | 'running' | 'deploying' | 'waiting';
export type PipelineResult = 'success' | 'failure' | 'cancelled';

export interface PipelineRun {
  /** The workflows the push ran; null, with the commit, where a repository publishes only its releases. */
  workflows: string[] | null;
  commit: string | null;
  result: PipelineResult;
  startedAt: string;
  seconds: number;
}

export interface PipelineJob {
  name: string;
  state: 'queued' | 'running' | 'success' | 'failure' | 'cancelled' | 'skipped';
  startedAt: string | null;
  step: string | null;
  stepsDone: number | null;
  stepsTotal: number | null;
}

export interface ActivePipelineRun {
  workflows: string[] | null;
  commit: string | null;
  state: 'queued' | 'running';
  startedAt: string;
  jobsTotal: number | null;
  jobsDone: number | null;
  /** Null where the jobs' names are not published. */
  jobs: PipelineJob[] | null;
}

/** `runs`, `failed`, `cancelled` and `successRate` are null where only the releases are published. */
export interface PipelineCi {
  windowDays: number;
  runs: number | null;
  succeeded: number;
  failed: number | null;
  cancelled: number | null;
  successRate: number | null;
  medianSeconds: number | null;
  slowestSeconds: number | null;
  recent: PipelineRun[];
  active: ActivePipelineRun[];
}

export interface PipelineDeploy {
  state: string | null;
  commit: string | null;
  releasedAt: string | null;
  candidate: string | null;
  attemptAt: string | null;
  checkedAt: string | null;
  /** Null while the deployer records none: that is not the same as none made. */
  deploys: number | null;
  failedDeploys: number | null;
  medianSeconds: number | null;
  lastSeconds: number | null;
}

export interface Pipeline {
  alias: string;
  node: string;
  /** Of the CI reading; the deploy comes with its own freshness. */
  status: ServiceStatus;
  observedAt: string | null;
  state: PipelineActivity | null;
  ci: PipelineCi | null;
  deploy: PipelineDeploy | null;
}

export interface Pipelines extends Snapshot {
  /** When the receiver made what is shown: a push and the answers after it carry the same time. */
  publishedAt: string;
  pipelines: Pipeline[];
}

export interface ApplicationHistoryPoint {
  startedAt: string;
  endedAt: string;
  memoryUsedBytes: number | null;
  memoryTotalBytes: number | null;
  applicationMemoryBytes: (number | null)[];
}

export interface ApplicationNodeHistory {
  alias: string;
  applications: string[];
  points: ApplicationHistoryPoint[];
}

export interface ApplicationHistory extends Snapshot {
  history: { window: Window; resolutionSeconds: number; nodes: ApplicationNodeHistory[] };
}

export interface Machine extends Snapshot {
  machine: {
    alias: string;
    hardware: {
      manufacturer: string | null;
      model: string | null;
      osVisibleMemoryBytes: number;
      cpu: {
        model: string | null;
        architecture: string;
        physicalCoreCount: number | null;
        logicalCpuCount: number;
      };
      memoryModules:
        | {
            capacityBytes: number;
            type: string | null;
            ratedSpeedMtPerSecond: number | null;
            configuredSpeedMtPerSecond: number | null;
          }[]
        | null;
    } | null;
    host: Reading & {
      metrics: Metrics;
      uptimeSeconds: number | null;
      loadAverage: { oneMinute: number; fiveMinutes: number; fifteenMinutes: number } | null;
    };
    filesystems: (Reading & {
      alias: string;
      totalBytes: number | null;
      availableBytes: number | null;
    })[];
    temperatures: (Reading & { alias: string; celsius: number | null })[];
    fans: (Reading & { alias: string; rpm: number | null })[];
    disks: {
      alias: string;
      hardware: { status: string; capacityBytes: number | null; model: string | null } | null;
      smart: Reading & { temperatureCelsius: number | null; healthPassed: boolean | null };
    }[];
    history: { window: Window; points: HistoryPoint[] };
    signals: HealthSignal[];
  };
}

/** `/api/v1/visitors.json`: who opened the dashboard. Bots and the owner are not in the totals. */
export interface Visitors {
  schemaVersion: number;
  generatedAt: string;
  /** Distinct addresses seen with a browser since counting began. */
  total: number;
  /** Of those, the ones seen in the last 24 hours. */
  lastDay: number;
  countingSince: string | null;
  /** Addresses show only their network, except to the owner's own networks. */
  masked: boolean;
  /** Newest first, at most 20; bots included, the one asking left out. */
  recent: RecentVisitor[];
}

export interface RecentVisitor {
  address: string;
  lastSeen: string;
  client: string;
  bot: boolean;
  visits: number;
}
