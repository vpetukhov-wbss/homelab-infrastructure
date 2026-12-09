import { TestBed } from '@angular/core/testing';
import { provideRouter } from '@angular/router';
import { afterEach, describe, expect, it } from 'vitest';
import { HealthSignal, ServiceReading, Services } from './contracts';
import { MachineServices } from './machine-services';
import { serviceChip } from './readings';
import { serviceFacts } from './service-facts';

function reading(alias: string, metrics: object | null, extra: Partial<ServiceReading> = {}) {
  return {
    alias,
    status: 'available',
    observedAt: '2026-12-09T09:00:00Z',
    metrics: metrics as ServiceReading['metrics'],
    signals: [],
    ...extra,
  } as ServiceReading;
}

function signal(severity: string, messageKey: string): HealthSignal {
  return { severity, messageKey, value: null, unit: null, threshold: null, window: null };
}

const snapshot = {
  schemaVersion: 1,
  generatedAt: '2026-12-09T09:00:00Z',
  nodes: [
    {
      alias: 'data-1',
      postgresql: [
        reading('postgresql-data-1', {
          inRecovery: false,
          databaseBytes: 45 * 1024 * 1024,
          connectedBackends: 7,
          transactionsPerSecond: 12.34,
        }),
      ],
      redis: [reading('redis-data-1', { usedMemoryBytes: 2 * 1024 * 1024, connectedClients: 1 })],
      dockerWorkloads: [
        reading(
          'postgres-primary',
          {
            state: 'running',
            health: 'healthy',
            restartCount: 0,
            usage: { status: 'available', memoryUsageBytes: 1024 ** 3 },
          },
          { signals: [signal('warning', 'docker.workload_unhealthy')] },
        ),
        reading('redis-primary', null, { status: 'stale' }),
      ],
    },
    { alias: 'gateway', dockerWorkloads: [reading('caddy', { state: 'running' })] },
  ],
} as unknown as Services;

describe('Services on a machine', () => {
  afterEach(() => TestBed.resetTestingModule());

  function render(services: Services | undefined, alias: string, failed = false) {
    TestBed.resetTestingModule();
    TestBed.configureTestingModule({ imports: [MachineServices], providers: [provideRouter([])] });
    const fixture = TestBed.createComponent(MachineServices);
    fixture.componentRef.setInput('services', services);
    fixture.componentRef.setInput('alias', alias);
    fixture.componentRef.setInput('failed', failed);
    fixture.detectChanges();
    return fixture.nativeElement as HTMLElement;
  }

  it('lists the services of this machine only, in the sections of the Services page', () => {
    const root = render(snapshot, 'data-1');
    expect([...root.querySelectorAll('h3')].map((heading) => heading.textContent)).toEqual([
      'Databases and queues',
      'Docker',
    ]);
    expect(
      [...root.querySelectorAll('.service-name strong')].map((name) => name.textContent),
    ).toEqual(['postgresql-data-1', 'redis-data-1', 'postgres-primary', 'redis-primary']);
    expect(root.textContent).not.toContain('caddy');
    expect(root.querySelector('p')?.textContent).toBe('4 services · 1 needs attention');
  });

  it('says what each service is doing, and what a machine asks for', () => {
    const root = render(snapshot, 'data-1');
    const rows = [...root.querySelectorAll('.service-row')].map((row) => row.textContent);
    expect(rows[0]).toContain('Primary · 45 MiB · 7 connections · 12.3 tx/s');
    expect(rows[2]).toContain('running · healthy · 1 GiB');
    expect(rows[2]).toContain('Needs attention');
    expect(rows[2]).toContain('One container woke up grumpy.');
    expect(rows[3]).toContain('Ghosted us');
  });

  it('does not claim there are none while the readings are still loading', () => {
    expect(render(undefined, 'data-1').textContent).toContain('Loading service readings…');
    expect(render(undefined, 'data-1', true).textContent).toContain('temporarily unavailable');
    expect(render(snapshot, 'node-without-services').textContent).toContain(
      'No services are published for this machine.',
    );
  });
});

describe('Facts about a service', () => {
  it('tells a container from its state, health, memory and restarts', () => {
    expect(
      serviceFacts('dockerWorkloads', {
        state: 'running',
        restartCount: 3,
        usage: { status: 'available', memoryUsageBytes: 2048 },
      }),
    ).toEqual(['running', '2 KiB', '3 restarts']);
    expect(serviceFacts('dockerWorkloads', { state: 'running', restartCount: 0 })).toEqual([
      'running',
    ]);
  });

  it('says a replica from a primary, and a down application', () => {
    expect(serviceFacts('postgresql', { inRecovery: true })).toEqual(['Replica']);
    expect(
      serviceFacts('applications', {
        expectedContainers: 5,
        runningContainers: 0,
        pausedContainers: 0,
      }),
    ).toEqual(['Down']);
    expect(
      serviceFacts('applications', {
        expectedContainers: 5,
        runningContainers: 4,
        pausedContainers: 1,
        memoryUsageBytes: 1024,
        cpuUsageCores: 0.052,
      }),
    ).toEqual(['4/5 up · 1 paused', '1 KiB', '0.05 cores']);
    expect(serviceFacts('applications', { cpuUsageCores: 0.0003 })).toEqual(['<0.01 cores']);
  });

  it('gives a release its commit, and a missing reading nothing', () => {
    expect(
      serviceFacts('releases', { commit: 'abc1234', releasedAt: '2026-12-09T07:27:07Z' })[0],
    ).toBe('abc1234');
    expect(serviceFacts('tls', null)).toEqual([]);
    expect(serviceFacts('gitea', { responseTimeMs: 5, databaseHealthy: false })).toEqual([
      '5 ms',
      'database unhealthy',
    ]);
    expect(serviceFacts('nginxAccess', { requests: 1, serverErrorPercent: 0 })).toEqual([
      '1 request',
      '0% errors',
    ]);
  });

  it('puts the chip of a service that asks for something apart from one that does not', () => {
    expect(serviceChip({ status: 'available', signals: [] })).toEqual({
      text: 'Still ticking',
      good: true,
      warn: false,
    });
    expect(
      serviceChip({ status: 'available', signals: [signal('info', 'release.refused')] }).good,
    ).toBe(true);
    expect(serviceChip({ status: 'available', signals: [signal('warning', 'x')] })).toEqual({
      text: 'Needs attention',
      good: false,
      warn: true,
    });
    expect(serviceChip({ status: 'stale', signals: [] })).toEqual({
      text: 'Ghosted us',
      good: false,
      warn: false,
    });
  });
});
