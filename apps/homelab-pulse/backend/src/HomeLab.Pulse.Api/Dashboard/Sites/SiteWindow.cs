namespace HomeLab.Pulse.Api.Dashboard.Sites;

// A window of the response times: how many parts it is drawn in, how long each is, and how long an answer is kept
// before it is counted again. The longer the window, the more checks to go through and the less a new one changes.
internal sealed record SiteWindow(string Name, int Buckets, int BucketSeconds, TimeSpan Lifetime)
{
    public static readonly IReadOnlyList<SiteWindow> All =
    [
        new("1h", 60, 60, TimeSpan.FromSeconds(10)),
        new("24h", 96, 15 * 60, TimeSpan.FromMinutes(1)),
        new("7d", 84, 2 * 3600, TimeSpan.FromMinutes(5)),
        new("30d", 60, 12 * 3600, TimeSpan.FromMinutes(15)),
    ];
}
