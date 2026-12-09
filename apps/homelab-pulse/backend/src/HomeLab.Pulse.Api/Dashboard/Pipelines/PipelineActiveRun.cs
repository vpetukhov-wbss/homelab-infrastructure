namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

public sealed record PipelineActiveRun
{
    // The workflows the push ran, by their short names.
    public IReadOnlyList<string>? Workflows { get; init; }

    public string? Commit { get; init; }

    public required string State { get; init; }

    public required DateTimeOffset StartedAt { get; init; }

    // Of the jobs found so far; null when the producer could not read them.
    public int? JobsTotal { get; init; }

    public int? JobsDone { get; init; }

    public IReadOnlyList<PipelineJob>? Jobs { get; init; }
}
