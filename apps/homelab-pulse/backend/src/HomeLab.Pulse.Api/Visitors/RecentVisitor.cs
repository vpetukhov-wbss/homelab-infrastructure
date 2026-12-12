namespace HomeLab.Pulse.Api.Visitors;

public sealed record RecentVisitor
{
    public required string Address { get; init; }

    public required DateTimeOffset LastSeen { get; init; }

    public required string Client { get; init; }

    public required bool Bot { get; init; }

    public required int Visits { get; init; }
}
