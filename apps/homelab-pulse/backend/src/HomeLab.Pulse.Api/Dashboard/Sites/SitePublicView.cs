namespace HomeLab.Pulse.Api.Dashboard.Sites;

// What a stranger is told: the one place that decides it, for the answers and the live connection alike.
internal static class SitePublicView
{
    private const int CommitLength = 7;

    public static SitesSnapshot Of(SitesSnapshot full, SiteCatalog catalog) => full with
    {
        Owner = false,
        Sites = full.Sites.Select(view => Of(view, catalog.Find(view.Alias))).OfType<SiteView>().ToArray(),
    };

    public static SiteDetail? Of(SiteDetail full, ApprovedSite site) => !site.IsPublic ? null : full with
    {
        Containers = site.IsStatusOnly ? null
            : full.Containers?.Select(container => container with { Version = Commit(container.Version) }).ToArray(),
        Outages = site.IsStatusOnly ? full.Outages.Select(outage => outage with { Cause = null }).ToArray() : full.Outages,
    };

    private static SiteView? Of(SiteView view, ApprovedSite? site) => site switch
    {
        not { IsPublic: true } => null,
        { IsStatusOnly: true } => view with
        {
            Url = null,
            Node = null,
            Cause = null,
            LastCheck = view.LastCheck is null ? null : view.LastCheck with { DirectMilliseconds = null },
            Memory = null,
            RunningSince = null,
            Version = null,
        },
        _ => view with { Version = Commit(view.Version?.Name) is null ? null : view.Version },
    };

    // Our own commit says nothing; the version of someone else's program says which holes to try.
    private static string? Commit(string? version) =>
        version is { Length: CommitLength } && version.All(char.IsAsciiHexDigitLower) ? version : null;
}
