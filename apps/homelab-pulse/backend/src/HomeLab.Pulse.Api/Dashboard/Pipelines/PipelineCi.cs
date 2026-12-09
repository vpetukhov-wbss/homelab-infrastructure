namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

// Without the failures (a private repository) Runs, Failed, Cancelled and SuccessRate are null, the recent runs are
// successful ones only, and no commit, workflow or job name is published.
public sealed record PipelineCi
{
    public required int WindowDays { get; init; }

    public int? Runs { get; init; }

    public required int Succeeded { get; init; }

    public int? Failed { get; init; }

    public int? Cancelled { get; init; }

    // Of the runs that finished with a result, in percent.
    public double? SuccessRate { get; init; }

    public int? MedianSeconds { get; init; }

    public int? SlowestSeconds { get; init; }

    // Newest first.
    public required IReadOnlyList<PipelineRun> Recent { get; init; }

    public required IReadOnlyList<PipelineActiveRun> Active { get; init; }
}
