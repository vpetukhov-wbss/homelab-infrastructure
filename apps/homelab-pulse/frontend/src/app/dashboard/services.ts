import { DatePipe, formatDate } from '@angular/common';
import { ChangeDetectionStrategy, Component, computed } from '@angular/core';
import { RouterLink } from '@angular/router';
import { ServiceKind, ServiceReading, Services, ServiceValue } from '../pulse/contracts';
import {
  bytes,
  needsAttention,
  pulseResource,
  readingStatus,
  serviceReadings,
  serviceRows,
  signalReading,
  signalTitle,
} from '../pulse/readings';

const sectionGroups: readonly { id: string; title: string; kinds: readonly ServiceKind[] }[] = [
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

@Component({
  selector: 'app-services',
  imports: [DatePipe, RouterLink],
  templateUrl: './services.html',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class ServicesPage {
  protected readonly request = pulseResource<Services>(() => '/api/v1/services.json');
  protected readonly groups = computed(() => {
    const rows = serviceRows(this.request.hasValue() ? this.request.value() : undefined);
    return sectionGroups.map((group) => ({
      ...group,
      rows: rows.filter((row) => group.kinds.includes(row.kind)),
    }));
  });
  protected readonly status = readingStatus;
  protected readonly attention = needsAttention;
  protected readonly signalTitle = signalTitle;
  protected readonly signalReading = signalReading;

  protected label(field: string): string {
    return field
      .replace(/([a-z])([A-Z])/g, '$1 $2')
      .replace(/^./, (initial) => initial.toUpperCase());
  }

  protected values(kind: ServiceKind, metrics: ServiceReading['metrics']) {
    const readings = serviceReadings(metrics);
    // The receiver leaves out what a release may not publish; no row for those.
    return kind === 'releases' ? readings.filter(([, value]) => value !== null) : readings;
  }

  protected format(field: string, value: ServiceValue): string {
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
}
