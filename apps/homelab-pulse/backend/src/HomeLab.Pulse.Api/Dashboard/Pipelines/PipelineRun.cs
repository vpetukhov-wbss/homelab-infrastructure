namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

public sealed record PipelineRun
{
    // The workflows the push ran, by their short names.
    public IReadOnlyList<string>? Workflows { get; init; }

    public string? Commit { get; init; }

    public required string Result { get; init; }

    public required DateTimeOffset StartedAt { get; init; }

    public required int Seconds { get; init; }
}
