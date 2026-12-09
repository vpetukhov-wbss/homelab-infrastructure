namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

// Public, because the hub pushes it to the browsers: IPulseClient is public.
public sealed record PipelinesSnapshot
{
    public required int SchemaVersion { get; init; }

    // When what is shown was made, by the receiver's clock. A push and the answers given after it carry the
    // same time, and so a slow answer made from the state before a push is never taken for a newer one.
    public required DateTimeOffset PublishedAt { get; init; }

    // When this answer or push was made, by the receiver's clock: the browser adds the time it has held it
    // to the age of a running pipeline, and so needs no clock of its own to agree with GitHub's.
    public required DateTimeOffset GeneratedAt { get; init; }

    public required IReadOnlyList<PipelineView> Pipelines { get; init; }
}
