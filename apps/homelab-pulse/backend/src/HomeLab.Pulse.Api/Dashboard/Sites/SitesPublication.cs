using HomeLab.Pulse.Api.Dashboard.Realtime;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// The same moment, for the owner and for a stranger.
internal sealed record PublishedSites(SitesSnapshot Full, SitesSnapshot Public, DateTimeOffset ExpiresAt)
{
    public SitesSnapshot For(bool isOwner) => isOwner ? Full : Public;
}

internal sealed class SitesPublication(SiteCatalog catalog, PulseBroadcastWorker broadcasts)
{
    private const int CheckSeconds = 15;

    private PublishedSites? _current;

    public PublishedSites? Current => Volatile.Read(ref _current);

    public void Publish(SitesProjectionResult projection, DateTimeOffset now)
    {
        var full = new SitesSnapshot
        {
            SchemaVersion = 1,
            PublishedAt = now,
            GeneratedAt = now,
            Owner = true,
            EverySeconds = CheckSeconds,
            CountedAt = projection.CountedAt,
            Sites = projection.Sites,
        };
        // Held a little longer than it is true, for the worker to replace it; if it cannot, there is no answer.
        var published = new PublishedSites(full, SitePublicView.Of(full, catalog), projection.FreshUntil + 5 * SitesWorker.Frequency);
        Volatile.Write(ref _current, published);
        broadcasts.Publish(published);
    }
}
