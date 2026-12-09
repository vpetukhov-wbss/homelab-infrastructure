namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

// The deployer's side of the same pipeline. Without the failures only live and deploying are states, and the
// failed deploys are not counted.
public sealed record PipelineDeploy
{
    public string? State { get; init; }

    public string? Commit { get; init; }

    public DateTimeOffset? ReleasedAt { get; init; }

    public string? Candidate { get; init; }

    // When the deploy now going began.
    public DateTimeOffset? AttemptAt { get; init; }

    public DateTimeOffset? CheckedAt { get; init; }

    // Of the last week; null while the deployer records none (an older one), which is not the same as none made.
    public int? Deploys { get; init; }

    public int? FailedDeploys { get; init; }

    public int? MedianSeconds { get; init; }

    public int? LastSeconds { get; init; }
}
