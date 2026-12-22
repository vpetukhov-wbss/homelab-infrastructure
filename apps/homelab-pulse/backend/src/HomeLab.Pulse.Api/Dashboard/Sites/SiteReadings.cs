namespace HomeLab.Pulse.Api.Dashboard.Sites;

internal sealed record SiteContainerReading
{
    public required DateTimeOffset At { get; init; }

    public required string State { get; init; }

    public long? Restarts { get; init; }

    public DateTimeOffset? StartedAt { get; init; }

    public DateTimeOffset? CreatedAt { get; init; }

    public string? Version { get; init; }

    public long? MemoryUsedBytes { get; init; }

    public long? MemoryLimitBytes { get; init; }

    public double? CpuCores { get; init; }

    public double? CpuLimitCores { get; init; }
}

internal sealed record SiteContainerSeries(SiteContainerReading Latest, IReadOnlyList<(DateTimeOffset At, double Cores)> Cpu);

// What is worth showing now but not worth a row in the database. After a restart it is empty and fills with the
// next sample of each agent; nothing is shown in its place until then.
internal sealed class SiteReadings
{
    internal static readonly TimeSpan LineLength = TimeSpan.FromMinutes(15);

    // The lanes show five minutes; a request that came late is still in time for them. The counter sends at most 40
    // of a site every 15 seconds.
    internal static readonly TimeSpan RequestsKept = TimeSpan.FromMinutes(6);
    private const int MaxRequests = 1000;

    private readonly Lock _gate = new();
    private readonly Dictionary<string, SiteCheckView> _checks = new(StringComparer.Ordinal);
    private readonly Dictionary<string, DateTimeOffset> _certificates = new(StringComparer.Ordinal);
    private readonly Dictionary<(string AgentId, string Source), SiteContainerSeries> _containers = [];
    private readonly Dictionary<string, List<SiteRequestView>> _requests = new(StringComparer.Ordinal);
    private DateTimeOffset? _countedAt;
    private long _revision;

    // Grows with every new check and with every count of the visits: what is published is made again then.
    public long Revision => Interlocked.Read(ref _revision);

    // When the edge's count last came.
    public DateTimeOffset? CountedAt
    {
        get
        {
            lock (_gate)
            {
                return _countedAt;
            }
        }
    }

    public SiteCheckView? Check(string site)
    {
        lock (_gate)
        {
            return _checks.GetValueOrDefault(site);
        }
    }

    public DateTimeOffset? CertificateExpiresAt(string site)
    {
        lock (_gate)
        {
            return _certificates.TryGetValue(site, out var expiresAt) ? expiresAt : null;
        }
    }

    public SiteContainerSeries? Container(SiteContainerSource container)
    {
        lock (_gate)
        {
            return _containers.GetValueOrDefault((container.AgentId, container.Source));
        }
    }

    public void Record(string site, SiteCheckView newest, DateTimeOffset? certificateExpiresAt)
    {
        lock (_gate)
        {
            if (_checks.TryGetValue(site, out var known) && known.At >= newest.At)
            {
                return;
            }

            _checks[site] = newest;
            if (certificateExpiresAt is { } expiresAt)
            {
                _certificates[site] = expiresAt;
            }
        }
    }

    public void ChecksChanged() => Interlocked.Increment(ref _revision);

    // Every count of the visits makes the list again, whether or not anything was counted: when it is sent is seen
    // by strangers too, and must not tell of a site that they do not see.
    public void Counted(DateTimeOffset at)
    {
        lock (_gate)
        {
            if (_countedAt is not { } known || at > known)
            {
                _countedAt = at;
            }
        }

        Interlocked.Increment(ref _revision);
    }

    // The counter sends the requests of the last minute every time, so most of them come more than once.
    public void Record(string site, IReadOnlyList<SiteRequestView> requests, DateTimeOffset now)
    {
        lock (_gate)
        {
            var kept = _requests.GetValueOrDefault(site) ?? [];
            var known = kept.ToHashSet();
            _requests[site] = kept.Concat(requests.Where(known.Add))
                .Where(request => now - request.At < RequestsKept)
                .OrderBy(request => request.At)
                .TakeLast(MaxRequests)
                .ToList();
        }
    }

    public IReadOnlyList<SiteRequestView> Requests(string site, DateTimeOffset since)
    {
        lock (_gate)
        {
            return _requests.GetValueOrDefault(site)?.Where(request => request.At > since).ToArray() ?? [];
        }
    }

    public void Record(SiteContainerSource container, SiteContainerReading reading)
    {
        var key = (container.AgentId, container.Source);
        lock (_gate)
        {
            var known = _containers.GetValueOrDefault(key);
            // A sample that waited in the agent's outbox comes after newer ones.
            if (known is not null && known.Latest.At >= reading.At)
            {
                return;
            }

            var line = (known?.Cpu ?? []).Where(point => reading.At - point.At < LineLength);
            _containers[key] = new SiteContainerSeries(
                reading, reading.CpuCores is { } cores ? [.. line, (reading.At, cores)] : [.. line]);
        }
    }
}
