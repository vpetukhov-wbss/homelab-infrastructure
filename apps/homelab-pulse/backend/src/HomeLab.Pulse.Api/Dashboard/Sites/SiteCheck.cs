namespace HomeLab.Pulse.Api.Dashboard.Sites;

// Stored as numbers: do not renumber.
internal enum SiteFailure
{
    None = 0,
    Edge = 1,
    Path = 2,
    App = 3,
    Certificate = 4,
}

// One check of one site, kept for 35 days. Times are seconds since 1970, UTC.
internal sealed class SiteCheck
{
    public required string Site { get; init; }

    public required long At { get; init; }

    public required SiteFailure Failure { get; init; }

    // Null when the check failed.
    public int? Microseconds { get; init; }

    public int? DirectMicroseconds { get; init; }

    public bool Failed => Failure != SiteFailure.None;
}
