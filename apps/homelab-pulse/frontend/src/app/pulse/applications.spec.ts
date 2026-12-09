import { describe, expect, it } from 'vitest';
import {
  applicationRows,
  applicationState,
  eventTitle,
  everythingElse,
  latestComplete,
  memoryCeiling,
  memoryShape,
  releaseLog,
  releaseNote,
} from './applications';
import { ApplicationHistoryPoint, ReleaseMetrics, ServiceReading, Services } from './contracts';
import { needsAttention, serviceRows, signalFlags } from './readings';

function reading(alias: string, metrics: object | null, extra: Partial<ServiceReading> = {}) {
  return {
    alias,
    status: 'available',
    observedAt: '2026-12-08T09:00:00Z',
    metrics: metrics as ServiceReading['metrics'],
    signals: [],
    ...extra,
  } as ServiceReading;
}

function running(running: number, extra: object = {}) {
  return { expectedContainers: 2, runningContainers: running, pausedContainers: 0, ...extra };
}

const release: ReleaseMetrics = {
  commit: 'aaaaaaa',
  releasedAt: '2026-12-08T08:00:00Z',
  checkedAt: '2026-12-08T09:00:00Z',
  state: 'live',
  candidate: null,
  events: [{ at: '2026-12-08T08:00:00Z', event: 'deployed', commit: 'aaaaaaa', reason: null }],
};

function services(applications: ServiceReading[], releases?: ServiceReading[]): Services {
  return {
    schemaVersion: 1,
    generatedAt: '2026-12-08T09:00:00Z',
    nodes: [{ alias: 'controller', applications, releases } as unknown as Services['nodes'][0]],
  };
}

describe('Applications', () => {
  it('joins each application with the release of the same name', () => {
    const rows = applicationRows(
      services(
        [reading('shop', running(2)), reading('db', running(1))],
        [reading('shop', release)],
      ),
    );
    expect(rows.map((row) => [row.reading.alias, row.release?.commit ?? null])).toEqual([
      ['shop', 'aaaaaaa'],
      ['db', null],
    ]);
  });

  it('survives a receiver that sends no releases or applications', () => {
    expect(applicationRows(services([reading('shop', running(2))]))[0].release).toBeNull();
    expect(applicationRows(undefined)).toEqual([]);
    expect(releaseLog(services([]), 6)).toEqual([]);
  });

  it('names what is wrong with the containers', () => {
    const state = (metrics: object | null, extra: Partial<ServiceReading> = {}) =>
      applicationState(applicationRows(services([reading('shop', metrics, extra)]))[0]);
    expect(state(running(2))).toEqual({ text: '2/2 up', good: true, warn: false });
    expect(state(running(0))).toEqual({ text: 'Down', good: false, warn: true });
    expect(state(running(1, { pausedContainers: 1 }))).toEqual({
      text: '1/2 up · 1 paused',
      good: true,
      warn: false,
    });
    expect(state(running(2, { unhealthyContainers: 1 })).warn).toBe(true);
    expect(state(null, { status: 'unavailable' })).toEqual({
      text: 'Unavailable',
      good: false,
      warn: false,
    });
  });

  it('says what the deployer is doing only when it is not simply live', () => {
    expect(releaseNote(release)).toBeNull();
    expect(releaseNote(null)).toBeNull();
    expect(releaseNote({ ...release, state: 'rolled-back', candidate: 'bbbbbbb' })).toBe(
      'rolled back bbbbbbb',
    );
    expect(releaseNote({ ...release, state: 'auth-failed' })).toBe('no access to GitHub');
    expect(releaseNote({ ...release, state: null })).toBeNull();
  });

  it('merges the release events, newest first', () => {
    const log = releaseLog(
      services(
        [],
        [
          reading('shop', release),
          reading('pulse', {
            ...release,
            events: [
              {
                at: '2026-12-08T08:30:00Z',
                event: 'refused',
                commit: 'ccccccc',
                reason: 'unsigned',
              },
              { at: '2026-12-07T08:00:00Z', event: 'deployed', commit: 'ddddddd', reason: null },
            ],
          }),
        ],
      ),
      2,
    );
    expect(log.map((item) => [item.application, item.commit])).toEqual([
      ['pulse', 'ccccccc'],
      ['shop', 'aaaaaaa'],
    ]);
    expect(eventTitle(log[0])).toBe('refused: unsigned');
    expect(eventTitle(log[1])).toBe('released');
  });
});

describe('Memory by application', () => {
  const point = (
    used: number | null,
    applications: (number | null)[],
  ): ApplicationHistoryPoint => ({
    startedAt: '2026-12-08T08:00:00Z',
    endedAt: '2026-12-08T08:15:00Z',
    memoryUsedBytes: used,
    memoryTotalBytes: 100,
    applicationMemoryBytes: applications,
  });

  it('keeps everything else only where every application is known', () => {
    expect(everythingElse(point(60, [10, 20]))).toBe(30);
    // Container readings taken a moment apart must not give a negative rest.
    expect(everythingElse(point(20, [15, 10]))).toBe(0);
    expect(everythingElse(point(60, [10, null]))).toBeNull();
    expect(everythingElse(point(null, [10, 20]))).toBeNull();
  });

  it('stacks the applications and breaks the bands where a reading is missing', () => {
    const shape = memoryShape([point(50, [25]), point(60, [null]), point(50, [25])], 1, 100);
    expect(shape.bands).toHaveLength(2);
    // Two separate pieces per band: nothing is drawn through the incomplete bucket.
    expect(shape.bands.map((band) => band.match(/M/g)?.length)).toEqual([2, 2]);
    // The bottom band reaches 25 of 100 (y 120 of 160), the rest ends at 50 (y 80).
    expect(shape.bands[0]).toContain(',120');
    expect(shape.bands[1]).toContain(',80');
    // The used-memory line still runs through the middle bucket.
    expect(shape.used.match(/M/g)).toHaveLength(1);
    expect(shape.used.match(/L/g)).toHaveLength(2);
  });

  it('shows no current values in the legend once the readings stopped stacking', () => {
    const fresh = point(50, [25]);
    expect(latestComplete([fresh, point(null, [null])])).toBe(fresh);
    expect(latestComplete([fresh, point(60, [null])])).toBe(fresh);
    expect(latestComplete([fresh, point(60, [null]), point(60, [null])])).toBeNull();
  });

  it('draws nothing for an empty window', () => {
    expect(memoryShape([], 1, 1)).toEqual({ bands: ['', ''], used: '' });
    expect(memoryCeiling([])).toBeNull();
  });

  it('ends the axis at the next whole GiB above the peak, never above the total', () => {
    const gib = 1024 ** 3;
    const window = (used: number) => [
      { ...point(used * gib, []), memoryTotalBytes: 7.5 * gib },
      { ...point(null, []), memoryTotalBytes: null },
    ];
    expect(memoryCeiling(window(3.2))).toBe(4 * gib);
    expect(memoryCeiling(window(7.2))).toBe(7.5 * gib);
    expect(memoryCeiling(window(0))).toBe(gib);
  });
});

describe('Signals', () => {
  it('lists the most severe first and tells a release from its application', () => {
    const signal = (severity: string, messageKey: string) => ({
      severity,
      messageKey,
      value: null,
      unit: null,
      threshold: null,
      window: null,
    });
    const snapshot = services(
      [reading('shop', null, { signals: [signal('critical', 'application.down')] })],
      [reading('shop', null, { signals: [signal('info', 'release.refused')] })],
    );
    const flags = signalFlags(
      [
        {
          alias: 'gateway',
          status: 'available',
          observedAt: null,
          metrics: {} as never,
          signals: [signal('warning', 'cpu.doing_overtime')],
        },
      ],
      serviceRows(snapshot),
    );
    expect(flags.map((flag) => [flag.label, flag.signal.severity])).toEqual([
      ['shop', 'critical'],
      ['gateway', 'warning'],
      ['shop release', 'info'],
    ]);
    expect(needsAttention([signal('info', 'release.refused')])).toBe(false);
    expect(needsAttention([signal('warning', 'release.rolled_back')])).toBe(true);
  });
});
