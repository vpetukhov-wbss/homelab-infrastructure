namespace HomeLab.Pulse.Api.Visitors;

// One public address that opened the dashboard. Kept until it has been away for the retention period.
internal sealed class Visitor
{
    public required string Address { get; init; }

    public long FirstSeenUtcTicks { get; init; }

    public long LastSeenUtcTicks { get; set; }

    public int Visits { get; set; }

    public required string Client { get; set; }

    public bool IsBot { get; set; }
}
