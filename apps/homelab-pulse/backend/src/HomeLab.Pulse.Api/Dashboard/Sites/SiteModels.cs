namespace HomeLab.Pulse.Api.Dashboard.Sites;

// What the browser is told; the same shapes are in the dashboard's sites-contracts.ts. A null is something that
// is not known, or not told to this reader (SitePublicView).
public sealed record SitesSnapshot
{
    public required int SchemaVersion { get; init; }

    public required DateTimeOffset PublishedAt { get; init; }

    public required DateTimeOffset GeneratedAt { get; init; }

    public required bool Owner { get; init; }

    public required int EverySeconds { get; init; }

    public required IReadOnlyList<SiteView> Sites { get; init; }
}

public sealed record SiteView
{
    public required string Alias { get; init; }

    public required string Name { get; init; }

    public required string About { get; init; }

    public required string Icon { get; init; }

    public required string Access { get; init; }

    public required string Detail { get; init; }

    public string? Url { get; init; }

    public string? Node { get; init; }

    public required string State { get; init; }

    public DateTimeOffset? Since { get; init; }

    public string? Cause { get; init; }

    public SiteCheckView? LastCheck { get; init; }

    public SiteRecent? Recent { get; init; }

    public required SiteHour LastHour { get; init; }

    public required SiteUptime Uptime { get; init; }

    public required IReadOnlyList<double?> Days { get; init; }

    public DateTimeOffset? CertificateExpiresAt { get; init; }

    public SiteMemory? Memory { get; init; }

    public DateTimeOffset? RunningSince { get; init; }

    public SiteVersion? Version { get; init; }
}

public sealed record SiteCheckView(DateTimeOffset At, double? Milliseconds, SiteCheckParts? Parts, double? DirectMilliseconds);

public sealed record SiteCheckParts(double Connect, double Encrypt, double Wait, double Download, double? Lookup);

public sealed record SiteRecent(DateTimeOffset At, IReadOnlyList<long> SecondsBefore, IReadOnlyList<double?> Milliseconds);

public sealed record SiteHour(int Checks, int Answered);

public sealed record SiteUptime(int Days, int Checks, int Answered);

public sealed record SiteMemory(long UsedBytes, long? LimitBytes);

public sealed record SiteVersion(string Name, DateTimeOffset? InstalledAt);

public sealed record SiteDetail
{
    public required int SchemaVersion { get; init; }

    public required DateTimeOffset GeneratedAt { get; init; }

    public required string Alias { get; init; }

    public IReadOnlyList<SiteContainerView>? Containers { get; init; }

    public required IReadOnlyList<SiteDayView> Days { get; init; }

    public required IReadOnlyList<SiteOutage> Outages { get; init; }

    public required SiteRecords Records { get; init; }
}

public sealed record SiteContainerView
{
    public required string Name { get; init; }

    public string? Version { get; init; }

    public required string State { get; init; }

    public DateTimeOffset? StartedAt { get; init; }

    public long? Restarts { get; init; }

    public long? MemoryUsedBytes { get; init; }

    public long? MemoryLimitBytes { get; init; }

    public double? CpuCores { get; init; }

    public double? CpuLimitCores { get; init; }

    public required IReadOnlyList<double> CpuLine { get; init; }
}

public sealed record SiteDayView(DateOnly Day, int Checks, int Answered);

public sealed record SiteOutage(DateTimeOffset StartedAt, DateTimeOffset? EndedAt, string? Cause);

public sealed record SiteRecords(DateTimeOffset? CountingSince, SiteRecord? Fastest, SiteRecord? Slowest, SiteRun? LongestRun);

public sealed record SiteRecord(double Milliseconds, DateTimeOffset At);

public sealed record SiteRun(DateTimeOffset StartedAt, DateTimeOffset? EndedAt);

public sealed record SiteHistory
{
    public required int SchemaVersion { get; init; }

    public required DateTimeOffset GeneratedAt { get; init; }

    public required string Alias { get; init; }

    public required string Window { get; init; }

    public required long BucketSeconds { get; init; }

    public required IReadOnlyList<int> Edges { get; init; }

    public required IReadOnlyList<SiteBucket> Buckets { get; init; }
}

public sealed record SiteBucket
{
    public required DateTimeOffset StartedAt { get; init; }

    public required int Checks { get; init; }

    public required int Failed { get; init; }

    public required IReadOnlyList<int> Steps { get; init; }

    public double? Median { get; init; }

    public double? P90 { get; init; }
}
