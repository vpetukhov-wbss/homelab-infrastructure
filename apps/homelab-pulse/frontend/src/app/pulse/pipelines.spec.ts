import { describe, expect, it } from 'vitest';
import {
  ActivePipelineRun,
  Pipeline,
  PipelineCi,
  PipelineDeploy,
  PipelineJob,
  PipelineRun,
  Pipelines,
} from './contracts';
import {
  ciTiles,
  deployStateText,
  deploySummary,
  elapsedSeconds,
  formatClock,
  formatDuration,
  jobMark,
  jobProgress,
  newerPipelines,
  pipelineChip,
  resultMark,
  runBars,
  showsNames,
  stepText,
  validPipelines,
} from './pipelines';

function snapshot(generatedAt: string, schemaVersion = 1, publishedAt = generatedAt): Pipelines {
  return { schemaVersion, publishedAt, generatedAt, pipelines: [] };
}

function run(result: PipelineRun['result'], seconds: number, named = true): PipelineRun {
  return {
    workflows: named ? ['ci'] : null,
    commit: named ? '1111111' : null,
    result,
    startedAt: '2026-01-27T11:00:00Z',
    seconds,
  };
}

function ci(overrides: Partial<PipelineCi> = {}): PipelineCi {
  return {
    windowDays: 7,
    runs: 5,
    succeeded: 4,
    failed: 1,
    cancelled: 0,
    successRate: 80,
    medianSeconds: 95,
    slowestSeconds: 130,
    recent: [],
    active: [],
    ...overrides,
  };
}

function pipeline(overrides: Partial<Pipeline> = {}): Pipeline {
  return {
    alias: 'site',
    node: 'edge',
    status: 'available',
    observedAt: '2026-01-27T12:00:00Z',
    state: 'idle',
    ci: ci(),
    deploy: null,
    ...overrides,
  };
}

describe('Pipelines synchronization', () => {
  it('keeps what the receiver made later, whichever arrives last', () => {
    const push = snapshot('2026-01-27T12:00:10Z');
    expect(newerPipelines(push, snapshot('2026-01-27T12:00:05Z'))).toBe(push);
    const later = snapshot('2026-01-27T12:00:15Z');
    expect(newerPipelines(push, later)).toBe(later);
    expect(newerPipelines(undefined, push)).toBe(push);
  });

  it('takes an answer made in the same moment: it is not older than the push', () => {
    const push = snapshot('2026-01-27T12:00:10Z');
    const answer = snapshot('2026-01-27T12:00:10Z');
    expect(newerPipelines(push, answer)).toBe(answer);
  });

  it('keeps a push over a slow answer made from the state before it, though stamped later', () => {
    const push = snapshot('2026-01-27T12:00:10Z');
    const slow = snapshot('2026-01-27T12:00:11Z', 1, '2026-01-27T12:00:08Z');
    expect(newerPipelines(push, slow)).toBe(push);
    expect(newerPipelines(slow, push)).toBe(push);
  });

  it('refreshes the clock from a later answer with the same content', () => {
    const push = snapshot('2026-01-27T12:00:10Z');
    const answer = snapshot('2026-01-27T12:00:17Z', 1, '2026-01-27T12:00:10Z');
    expect(newerPipelines(push, answer)).toBe(answer);
  });

  it('refuses what it cannot read', () => {
    const current = snapshot('2026-01-27T12:00:10Z');
    expect(newerPipelines(current, snapshot('2026-01-27T12:00:20Z', 2))).toBe(current);
    expect(newerPipelines(current, snapshot('not a time'))).toBe(current);
    expect(newerPipelines(undefined, snapshot('2026-01-27T12:00:20Z', 2))).toBeUndefined();
    expect(newerPipelines(current, snapshot('2026-01-27T12:00:20Z', 1, 'not a time'))).toBe(
      current,
    );
    expect(validPipelines({ ...current, pipelines: null as unknown as [] })).toBe(false);
  });
});

describe('The clock of a running pipeline', () => {
  it('counts from the receiver’s time at the answer, and then the time the browser held it', () => {
    // 83 s between the start and the answer, then 4.5 s on this page.
    expect(elapsedSeconds('2026-01-27T11:58:37Z', '2026-01-27T12:00:00Z', 4500)).toBe(87);
  });

  it('never shows a run as starting in the future, and gives nothing for a time it cannot read', () => {
    expect(elapsedSeconds('2026-01-27T12:00:05Z', '2026-01-27T12:00:00Z', 0)).toBe(0);
    expect(elapsedSeconds('whenever', '2026-01-27T12:00:00Z', 0)).toBeNull();
    expect(elapsedSeconds(null, '2026-01-27T12:00:00Z', 0)).toBeNull();
    expect(elapsedSeconds('2026-01-27T11:00:00Z', 'then', 0)).toBeNull();
    expect(elapsedSeconds('2026-01-27T11:00:00Z', '2026-01-27T12:00:00Z', Number.NaN)).toBeNull();
  });

  it('writes a duration and a running clock each in its own form', () => {
    expect(formatDuration(0)).toBe('0 s');
    expect(formatDuration(59.4)).toBe('59 s');
    expect(formatDuration(95)).toBe('1 min 35 s');
    expect(formatDuration(3665)).toBe('1 h 01 min');
    expect(formatDuration(null)).toBe('—');
    expect(formatDuration(-1)).toBe('—');
    expect(formatClock(0)).toBe('0:00');
    expect(formatClock(83.9)).toBe('1:23');
    expect(formatClock(3729)).toBe('1:02:09');
    expect(formatClock(null)).toBe('—');
    expect(formatClock(Number.NaN)).toBe('—');
  });
});

describe('The chip of a pipeline', () => {
  it('says what is going on, with a pulse for what moves', () => {
    expect(pipelineChip(pipeline({ state: 'running' }))).toEqual({
      text: 'Running',
      tone: 'live',
      live: true,
    });
    expect(pipelineChip(pipeline({ state: 'queued' })).text).toBe('Queued');
    expect(pipelineChip(pipeline({ state: 'deploying' })).live).toBe(true);
    const waiting = pipelineChip(pipeline({ state: 'waiting' }));
    expect(waiting.text).toBe('Waiting for CI');
    expect(waiting.live).toBe(false);
  });

  it('judges an idle pipeline by its newest run only where failures are published', () => {
    const passing = pipeline({ ci: ci({ recent: [run('success', 90), run('failure', 30)] }) });
    expect(pipelineChip(passing)).toMatchObject({ text: 'Passing', tone: 'good' });
    const failing = pipeline({ ci: ci({ recent: [run('failure', 30), run('success', 90)] }) });
    expect(pipelineChip(failing)).toMatchObject({ text: 'Failing', tone: 'warn' });
    // Without the failures the newest listed run proves nothing: a failed one may be newer.
    const withoutFailures = pipeline({
      ci: ci({ runs: null, failed: null, recent: [run('success', 90, false)] }),
    });
    expect(pipelineChip(withoutFailures)).toMatchObject({ text: 'Idle', tone: 'quiet' });
    expect(pipelineChip(pipeline({ ci: ci({ recent: [run('cancelled', 5)] }) })).text).toBe('Idle');
  });

  it('keeps a reading that is missing apart from one that says nothing is going on', () => {
    expect(pipelineChip(pipeline({ status: 'stale', state: null, ci: null }))).toMatchObject({
      text: 'Ghosted us',
      tone: 'warn',
    });
    expect(pipelineChip(pipeline({ status: 'unknown', state: null, ci: null })).text).toBe(
      'Waiting on a reading',
    );
    expect(pipelineChip(pipeline({ status: 'unavailable', state: null, ci: null })).tone).toBe(
      'quiet',
    );
  });
});

describe('The numbers of the week', () => {
  it('shows four tiles where the failures are published', () => {
    const tiles = ciTiles(ci());
    expect(tiles.map((tile) => [tile.label, tile.value])).toEqual([
      ['Runs', '5'],
      ['Success rate', '80%'],
      ['Median run', '1 min 35 s'],
      ['Slowest run', '2 min 10 s'],
    ]);
    expect(tiles[1].hint).toBe('of 5 that finished');
    expect(ciTiles(ci({ successRate: 83.33 }))[1].value).toBe('83.3%');
  });

  it('shows the three that say nothing of failures where only releases are published', () => {
    const tiles = ciTiles(ci({ runs: null, failed: null, cancelled: null, successRate: null }));
    expect(tiles.map((tile) => tile.label)).toEqual([
      'Successful runs',
      'Median run',
      'Slowest run',
    ]);
    expect(JSON.stringify(tiles)).not.toMatch(/fail|rate/i);
  });

  it('does not invent a rate or a time for a week without them', () => {
    const quiet = ciTiles(
      ci({
        runs: 0,
        succeeded: 0,
        failed: 0,
        successRate: null,
        medianSeconds: null,
        slowestSeconds: null,
      }),
    );
    expect(quiet.map((tile) => tile.value)).toEqual(['0', '—', '—', '—']);
    expect(quiet[1].hint).toBeNull();
  });

  it('draws each run against the slowest listed, and never as nothing', () => {
    const bars = runBars([run('success', 100), run('failure', 50), run('success', 1)]);
    expect(bars.map((bar) => bar.percent)).toEqual([100, 50, 4]);
    expect(runBars([])).toEqual([]);
    expect(runBars([run('success', 0)])[0].percent).toBe(4);
  });

  it('tells whether the runs carry names', () => {
    expect(showsNames(ci({ recent: [run('success', 5)] }))).toBe(true);
    expect(showsNames(ci({ recent: [run('success', 5, false)] }))).toBe(false);
    expect(showsNames(ci())).toBe(false);
  });

  it('gives every result a word as well as a sign', () => {
    expect(resultMark('success')).toEqual({ glyph: '✓', text: 'Passed', tone: 'good' });
    expect(resultMark('failure').text).toBe('Failed');
    expect(resultMark('cancelled').tone).toBe('quiet');
  });
});

describe('What is running now', () => {
  function active(overrides: Partial<ActivePipelineRun> = {}): ActivePipelineRun {
    return {
      workflows: ['ci'],
      commit: '4444444',
      state: 'running',
      startedAt: '2026-01-27T11:59:00Z',
      jobsTotal: 3,
      jobsDone: 1,
      jobs: null,
      ...overrides,
    };
  }

  function job(overrides: Partial<PipelineJob> = {}): PipelineJob {
    return {
      name: 'test',
      state: 'running',
      startedAt: null,
      step: 'Run suite',
      stepsDone: 2,
      stepsTotal: 5,
      ...overrides,
    };
  }

  it('measures the progress in jobs, and says nothing where the jobs are not known', () => {
    expect(jobProgress(active())).toEqual({ done: 1, total: 3, percent: 33 });
    expect(jobProgress(active({ jobsDone: 9 }))).toEqual({ done: 3, total: 3, percent: 100 });
    expect(jobProgress(active({ jobsTotal: null }))).toBeNull();
    expect(jobProgress(active({ jobsDone: null }))).toBeNull();
    expect(jobProgress(active({ jobsTotal: 0, jobsDone: 0 }))).toBeNull();
  });

  it('names the step of the job that is running, counted from one', () => {
    expect(stepText(job())).toBe('Run suite · step 3 of 5');
    expect(stepText(job({ stepsDone: null, stepsTotal: null }))).toBe('Run suite');
    expect(stepText(job({ state: 'success' }))).toBeNull();
    expect(stepText(job({ step: null }))).toBeNull();
  });

  it('marks each state of a job with a sign and a word', () => {
    expect(jobMark('running')).toEqual({ glyph: '●', text: 'running' });
    expect(jobMark('queued').text).toBe('waiting');
    expect(jobMark('failure').glyph).toBe('✕');
  });
});

describe('The deploy', () => {
  function deploy(overrides: Partial<PipelineDeploy> = {}): PipelineDeploy {
    return {
      state: 'live',
      commit: 'aaaaaaa',
      releasedAt: '2026-01-27T11:00:00Z',
      candidate: null,
      attemptAt: null,
      checkedAt: null,
      deploys: 6,
      failedDeploys: 1,
      medianSeconds: 75,
      lastSeconds: 80,
      ...overrides,
    };
  }

  it('sums up the week, and counts failures only where they are published', () => {
    expect(deploySummary(deploy())).toBe('6 deploys in 7 days, 1 failed, median 1 min 15 s');
    expect(deploySummary(deploy({ deploys: 1, failedDeploys: 0, medianSeconds: null }))).toBe(
      '1 deploy in 7 days',
    );
    expect(deploySummary(deploy({ failedDeploys: null }))).not.toContain('failed');
  });

  it('says nothing of the week while the deployer records none', () => {
    expect(deploySummary(deploy({ deploys: null, failedDeploys: null }))).toBeNull();
    expect(deploySummary(deploy({ deploys: 0, failedDeploys: 0, medianSeconds: null }))).toBe(
      '0 deploys in 7 days',
    );
  });

  it('puts the deployer’s states in words, and nothing for a state it does not know', () => {
    expect(deployStateText('ci-failed')).toBe('CI failed');
    expect(deployStateText('rolled-back')).toBe('Rolled back');
    expect(deployStateText('live')).toBeNull();
    expect(deployStateText(null)).toBeNull();
  });
});
