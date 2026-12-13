namespace HomeLab.Pulse.Api.Visitors;

public sealed record VisitorsSnapshot
{
    public required int SchemaVersion { get; init; }

    public required DateTimeOffset GeneratedAt { get; init; }

    // Distinct addresses ever seen with a browser, without bots and the owner.
    public required long Total { get; init; }

    // Of those, the ones seen in the last 24 hours.
    public required int LastDay { get; init; }

    // When the first counted visitor came; null before then.
    public required DateTimeOffset? CountingSince { get; init; }

    // True when the addresses below show only their network: always, except to the owner's own networks.
    public required bool Masked { get; init; }

    // The latest visitors, bots included and the one asking left out, newest first.
    public required IReadOnlyList<RecentVisitor> Recent { get; init; }
}
