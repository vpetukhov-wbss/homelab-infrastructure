import { DatePipe } from '@angular/common';
import { ChangeDetectionStrategy, Component, computed } from '@angular/core';
import { RouterLink } from '@angular/router';
import { ServiceKind, ServiceReading, Services } from '../pulse/contracts';
import {
  fieldLabel,
  formatServiceValue,
  pulseResource,
  serviceChip,
  serviceGroups,
  serviceReadings,
  serviceRows,
  signalReading,
  signalTitle,
} from '../pulse/readings';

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
    return serviceGroups.map((group) => ({
      ...group,
      rows: rows.filter((row) => group.kinds.includes(row.kind)),
    }));
  });
  protected readonly chip = serviceChip;
  protected readonly label = fieldLabel;
  protected readonly format = formatServiceValue;
  protected readonly signalTitle = signalTitle;
  protected readonly signalReading = signalReading;

  protected values(kind: ServiceKind, metrics: ServiceReading['metrics']) {
    const readings = serviceReadings(metrics);
    // The receiver leaves out what a release may not publish; no row for those.
    return kind === 'releases' ? readings.filter(([, value]) => value !== null) : readings;
  }
}
