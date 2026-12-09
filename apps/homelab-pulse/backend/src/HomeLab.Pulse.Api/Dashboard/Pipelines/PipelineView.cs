namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

public sealed record PipelineView
{
    public required string Alias { get; init; }

    public required string Node { get; init; }

    // Of the CI reading: available, stale, unavailable or unknown (not heard of yet).
    public required string Status { get; init; }

    public DateTimeOffset? ObservedAt { get; init; }

    // What the pipeline is doing now: idle, queued, running, deploying or waiting; null when nothing is known.
    public string? State { get; init; }

    public PipelineCi? Ci { get; init; }

    public PipelineDeploy? Deploy { get; init; }
}
