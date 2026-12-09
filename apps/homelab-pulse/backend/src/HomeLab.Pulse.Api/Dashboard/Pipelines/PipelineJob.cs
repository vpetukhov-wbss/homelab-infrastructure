namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

public sealed record PipelineJob
{
    public required string Name { get; init; }

    public required string State { get; init; }

    public DateTimeOffset? StartedAt { get; init; }

    public string? Step { get; init; }

    public int? StepsDone { get; init; }

    public int? StepsTotal { get; init; }
}
