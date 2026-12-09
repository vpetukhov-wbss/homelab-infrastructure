import { DatePipe } from '@angular/common';
import { ChangeDetectionStrategy, Component, inject } from '@angular/core';
import { Pipeline } from '../pulse/contracts';
import {
  ciTiles,
  deploySummary,
  deployStateText,
  formatClock,
  formatDuration,
  jobMark,
  jobProgress,
  pipelineChip,
  resultMark,
  runBars,
  showsNames,
  stepText,
} from '../pulse/pipelines';
import { PipelinesStore } from '../pulse/pipelines-store';

@Component({
  selector: 'app-pipelines',
  imports: [DatePipe],
  providers: [PipelinesStore],
  templateUrl: './pipelines.html',
  changeDetection: ChangeDetectionStrategy.OnPush,
})
export class PipelinesPage {
  protected readonly store = inject(PipelinesStore);
  protected readonly chipOf = pipelineChip;
  protected readonly tiles = ciTiles;
  protected readonly bars = runBars;
  protected readonly resultOf = resultMark;
  protected readonly jobOf = jobMark;
  protected readonly showsNames = showsNames;
  protected readonly progress = jobProgress;
  protected readonly step = stepText;
  protected readonly duration = formatDuration;
  protected readonly summary = deploySummary;
  protected readonly stateText = deployStateText;

  /** A running clock: how long a run, a job or a deploy has been going. */
  protected clock(startedAt: string | null | undefined): string {
    return formatClock(this.store.elapsed(startedAt));
  }

  /** Why a pipeline has no live numbers, when it has none. */
  protected note(pipeline: Pipeline): string | null {
    if (pipeline.status === 'available') return null;
    return {
      unknown: 'Waiting for the first reading from GitHub.',
      stale: 'No fresh reading from GitHub; what is shown is from the last one.',
      unavailable: 'GitHub could not be asked just now.',
    }[pipeline.status];
  }
}
