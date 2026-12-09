import {
  ActivePipelineRun,
  Pipeline,
  PipelineCi,
  PipelineDeploy,
  PipelineJob,
  PipelineResult,
  PipelineRun,
  Pipelines,
} from './contracts';
import { readingStatus } from './readings';

/** A snapshot this page knows how to read. */
export function validPipelines(snapshot: Pipelines): boolean {
  return (
    snapshot.schemaVersion === 1 &&
    Array.isArray(snapshot.pipelines) &&
    !Number.isNaN(Date.parse(snapshot.generatedAt)) &&
    !Number.isNaN(Date.parse(snapshot.publishedAt))
  );
}

/**
 * The newer of two snapshots, by when the receiver made what they show (`publishedAt`): an answer
 * made from the state before a push never replaces the push, however late it is stamped. Of two
 * with the same content the later `generatedAt` wins, since it is the better anchor for the clock.
 */
export function newerPipelines(
  current: Pipelines | undefined,
  next: Pipelines,
): Pipelines | undefined {
  if (!validPipelines(next)) return current;
  if (!current) return next;
  const made = Date.parse(next.publishedAt) - Date.parse(current.publishedAt);
  if (made !== 0) return made > 0 ? next : current;
  return Date.parse(next.generatedAt) >= Date.parse(current.generatedAt) ? next : current;
}

/**
 * Seconds since `startedAt`, as of now. It starts from the receiver's own clock at the answer and
 * adds the time the browser has held it, so a wrong clock on this machine cannot show a run that
 * began in the future or ran for hours.
 */
export function elapsedSeconds(
  startedAt: string | null | undefined,
  generatedAt: string,
  heldMilliseconds: number,
): number | null {
  const started = Date.parse(startedAt ?? '');
  const answered = Date.parse(generatedAt);
  if (Number.isNaN(started) || Number.isNaN(answered) || !Number.isFinite(heldMilliseconds)) {
    return null;
  }
  return Math.max(0, Math.floor((answered - started + Math.max(0, heldMilliseconds)) / 1000));
}

/** "45 s", "1 min 35 s", "1 h 05 min": how long something took. */
export function formatDuration(seconds: number | null | undefined): string {
  if (seconds == null || !Number.isFinite(seconds) || seconds < 0) return '—';
  const total = Math.round(seconds);
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  if (hours) return `${hours} h ${String(minutes).padStart(2, '0')} min`;
  if (minutes) return `${minutes} min ${String(total % 60).padStart(2, '0')} s`;
  return `${total} s`;
}

/** "0:42", "12:05", "1:02:09": a clock that runs while something does. */
export function formatClock(seconds: number | null | undefined): string {
  if (seconds == null || !Number.isFinite(seconds) || seconds < 0) return '—';
  const total = Math.floor(seconds);
  const hours = Math.floor(total / 3600);
  const minutes = Math.floor((total % 3600) / 60);
  const rest = String(total % 60).padStart(2, '0');
  return hours ? `${hours}:${String(minutes).padStart(2, '0')}:${rest}` : `${minutes}:${rest}`;
}

export type ChipTone = 'live' | 'good' | 'warn' | 'quiet';

/** What the card says about the pipeline at a glance. */
export function pipelineChip(pipeline: Pipeline): { text: string; tone: ChipTone; live: boolean } {
  const activity = {
    running: 'Running',
    queued: 'Queued',
    deploying: 'Deploying',
    waiting: 'Waiting for CI',
  } as const;
  if (pipeline.state && pipeline.state !== 'idle') {
    return { text: activity[pipeline.state], tone: 'live', live: pipeline.state !== 'waiting' };
  }
  if (pipeline.state === 'idle') {
    // Only where the failures are published does the newest run say how the pipeline stands.
    const newest = pipeline.ci?.runs == null ? undefined : pipeline.ci.recent[0];
    if (newest?.result === 'failure') return { text: 'Failing', tone: 'warn', live: false };
    if (newest?.result === 'success') return { text: 'Passing', tone: 'good', live: false };
    return { text: 'Idle', tone: 'quiet', live: false };
  }
  return {
    text: readingStatus(pipeline.status),
    tone: pipeline.status === 'stale' ? 'warn' : 'quiet',
    live: false,
  };
}

export interface Tile {
  label: string;
  value: string;
  hint: string | null;
}

/** The week in four numbers; three where the failures are not published. */
export function ciTiles(ci: PipelineCi): Tile[] {
  const week = `last ${ci.windowDays} days`;
  const timed: Tile[] = [
    { label: 'Median run', value: formatDuration(ci.medianSeconds), hint: 'successful runs' },
    { label: 'Slowest run', value: formatDuration(ci.slowestSeconds), hint: 'successful runs' },
  ];
  if (ci.runs == null) {
    return [{ label: 'Successful runs', value: String(ci.succeeded), hint: week }, ...timed];
  }
  const decided = ci.succeeded + (ci.failed ?? 0);
  const rate = ci.successRate == null ? '—' : `${Number(ci.successRate.toFixed(1))}%`;
  return [
    { label: 'Runs', value: String(ci.runs), hint: week },
    { label: 'Success rate', value: rate, hint: decided ? `of ${decided} that finished` : null },
    ...timed,
  ];
}

/** Whether the runs come with their workflows and commit: not where only the releases are published. */
export function showsNames(ci: PipelineCi): boolean {
  return ci.recent.some((run) => run.workflows !== null);
}

export interface RunBar {
  run: PipelineRun;
  /** Of the slowest run listed, so that the bars compare with each other. */
  percent: number;
}

export function runBars(runs: readonly PipelineRun[]): RunBar[] {
  const slowest = Math.max(1, ...runs.map((run) => run.seconds));
  return runs.map((run) => ({
    run,
    percent: Math.min(100, Math.max(4, Math.round((100 * run.seconds) / slowest))),
  }));
}

/** The mark of a finished run: the word comes with it, so that colour is never all there is. */
export function resultMark(result: PipelineResult): {
  glyph: string;
  text: string;
  tone: ChipTone;
} {
  return {
    success: { glyph: '✓', text: 'Passed', tone: 'good' as const },
    failure: { glyph: '✕', text: 'Failed', tone: 'warn' as const },
    cancelled: { glyph: '–', text: 'Cancelled', tone: 'quiet' as const },
  }[result];
}

export function jobMark(state: PipelineJob['state']): { glyph: string; text: string } {
  return {
    success: { glyph: '✓', text: 'passed' },
    failure: { glyph: '✕', text: 'failed' },
    cancelled: { glyph: '–', text: 'cancelled' },
    skipped: { glyph: '–', text: 'skipped' },
    running: { glyph: '●', text: 'running' },
    queued: { glyph: '○', text: 'waiting' },
  }[state];
}

/** How far a run has got, in jobs; null where the jobs could not be read. */
export function jobProgress(
  run: ActivePipelineRun,
): { done: number; total: number; percent: number } | null {
  if (run.jobsTotal == null || run.jobsDone == null || run.jobsTotal <= 0) return null;
  const done = Math.min(run.jobsDone, run.jobsTotal);
  return { done, total: run.jobsTotal, percent: Math.round((100 * done) / run.jobsTotal) };
}

/** "Run suite · step 2 of 5", for the job that is running. */
export function stepText(job: PipelineJob): string | null {
  if (job.state !== 'running' || !job.step) return null;
  return job.stepsTotal
    ? `${job.step} · step ${(job.stepsDone ?? 0) + 1} of ${job.stepsTotal}`
    : job.step;
}

/** What the deployer has done with the week's pushes, in a sentence; null where it does not say. */
export function deploySummary(deploy: PipelineDeploy): string | null {
  if (deploy.deploys == null) return null;
  const count = `${deploy.deploys} ${deploy.deploys === 1 ? 'deploy' : 'deploys'}`;
  const failed = deploy.failedDeploys ? `, ${deploy.failedDeploys} failed` : '';
  const median =
    deploy.medianSeconds == null ? '' : `, median ${formatDuration(deploy.medianSeconds)}`;
  return `${count} in 7 days${failed}${median}`;
}

/** The deployer's states that are not a plain "live", in the words of the card. */
export function deployStateText(state: string | null): string | null {
  const text: Record<string, string> = {
    deploying: 'Deploying',
    waiting: 'Waiting for CI',
    'auth-failed': 'No access to GitHub',
    'ci-failed': 'CI failed',
    refused: 'Commit refused',
    'rolled-back': 'Rolled back',
    'rollback-failed': 'Rollback check failed',
  };
  return state ? (text[state] ?? null) : null;
}
