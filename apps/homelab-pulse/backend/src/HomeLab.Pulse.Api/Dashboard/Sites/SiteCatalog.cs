namespace HomeLab.Pulse.Api.Dashboard.Sites;

// Source is the agent's name for the container. The main one is the site's own program: its version and its
// start are the site's.
internal sealed record SiteContainerSource(string Name, string AgentId, string Source, bool IsMain);

internal sealed record ApprovedSite
{
    public required string Alias { get; init; }

    public required string Name { get; init; }

    public required string About { get; init; }

    public required string Icon { get; init; }

    // Open to all: anyone can open the site itself. The other kind answers over WireGuard only.
    public required bool IsPublic { get; init; }

    // A stranger sees it in the list: every public site, and a private one the owner chose to show. That one is
    // still private and says so; to a stranger it is a name and a status. A private site that is not listed does
    // not exist for a stranger.
    public required bool IsListed { get; init; }

    // Of a listed site with this set, a stranger learns only whether it works and how fast.
    public required bool IsStatusOnly { get; init; }

    // The edge counts the requests to it. Of a site that is not counted nothing is shown in the visits' place: not
    // a zero.
    public required bool IsCounted { get; init; }

    public required Uri? Url { get; init; }

    // The public alias of the machine it runs on.
    public required string Node { get; init; }

    public required IReadOnlyList<SiteContainerSource> Containers { get; init; }
}

internal sealed class SiteCatalog
{
    private const int MaxSites = 16;
    private const int MaxContainers = 12;
    private const int MaxTextLength = 80;
    private static readonly string[] Icons =
        ["globe", "inbox", "pulse", "food", "sliders", "archive", "code", "logs", "key", "queue"];

    public SiteCatalog(PublicCatalog publicCatalog, IConfiguration configuration)
    {
        var agents = publicCatalog.Nodes.ToDictionary(node => node.Alias, node => node.AgentId, StringComparer.Ordinal);
        var entries = configuration.GetSection("Dashboard:Sites").GetChildren().Take(MaxSites + 1).ToArray();
        // In the order they are listed, which is the order they are shown in.
        Sites = entries.Select(entry => ReadSite(entry, agents)).ToArray();
        Checker = configuration["Dashboard:SiteChecker"];
        Counter = configuration["Dashboard:SiteCounter"];
        Home = configuration["Dashboard:SiteHome"];
        if (entries.Length > MaxSites
            || Sites.Select(site => site.Alias).Distinct(StringComparer.Ordinal).Count() != Sites.Count
            || (Sites.Count > 0 && !agents.ContainsValue(Checker ?? ""))
            || (Counter is not null && !agents.ContainsValue(Counter))
            || (Counter is null && Sites.Any(site => site.IsCounted))
            || (Home is not null && (Home.Length != 2 || !Home.All(char.IsAsciiLetterUpper))))
        {
            throw InvalidCatalog();
        }
    }

    public IReadOnlyList<ApprovedSite> Sites { get; }

    // The one agent whose checks are believed.
    public string? Checker { get; }

    // The one agent whose count of the visits is believed: the edge's. Without one nothing is counted.
    public string? Counter { get; }

    // The country the lab is in, as a code of two letters: where the map's visitors come to.
    public string? Home { get; }

    public ApprovedSite? Find(string alias) => Sites.FirstOrDefault(site => site.Alias == alias);

    private static ApprovedSite ReadSite(IConfigurationSection entry, Dictionary<string, string> agents)
    {
        Uri? url = null;
        if (entry["Alias"] is not { } alias || !PublicCatalog.IsAlias(alias)
            || !Icons.Contains(entry["Icon"], StringComparer.Ordinal)
            || entry["Node"] is not { } node || !agents.ContainsKey(node)
            || (entry["Url"] is { } address
                && (!Uri.TryCreate(address, UriKind.Absolute, out url) || url.Scheme != Uri.UriSchemeHttps)))
        {
            throw InvalidCatalog();
        }

        var containers = entry.GetSection("Containers").GetChildren().Select(item => ReadContainer(item, agents)).ToArray();
        if (containers.Length > MaxContainers || containers.Count(container => container.IsMain) > 1)
        {
            throw InvalidCatalog();
        }

        var isPublic = Choice(entry["Access"], "public", "private");
        var isStatusOnly = Choice(entry["Detail"], "status", "full");
        // Listing is for a private site, and only with its status: a public site is shown already, and a private
        // one shown with its details would be the opposite of private.
        // The JSON file the receiver reads gives a boolean as "True", a string as it is: bool.TryParse takes both.
        if (!bool.TryParse(entry["Listed"] ?? bool.FalseString, out var isShown) || (isShown && (isPublic || !isStatusOnly)))
        {
            throw InvalidCatalog();
        }

        return new ApprovedSite
        {
            Alias = alias,
            Name = Text(entry["Name"]),
            About = Text(entry["About"]),
            Icon = entry["Icon"]!,
            IsPublic = isPublic,
            IsListed = isPublic || isShown,
            IsStatusOnly = isStatusOnly,
            IsCounted = Choice(entry["Visits"] ?? "none", "counted", "none"),
            Url = url,
            Node = node,
            Containers = containers,
        };
    }

    private static SiteContainerSource ReadContainer(IConfigurationSection item, Dictionary<string, string> agents) =>
        item["Node"] is { } node && agents.TryGetValue(node, out var agentId)
        && item["Source"] is { } source && PublicCatalog.IsAlias(source)
            ? new SiteContainerSource(Text(item["Name"]), agentId, source, item.GetValue("Main", defaultValue: false))
            : throw InvalidCatalog();

    private static string Text(string? value) =>
        value is { Length: > 0 and <= MaxTextLength } ? value : throw InvalidCatalog();

    private static bool Choice(string? value, string whenTrue, string whenFalse) =>
        value == whenTrue || (value == whenFalse ? false : throw InvalidCatalog());

    private static InvalidOperationException InvalidCatalog() =>
        new("Dashboard sites require unique aliases, a name, an icon, an approved node, an access and a detail level, and a checker; a listed site is a private one that shows its status only; counted visits require a counter, which must be an approved node, and a home is a country code.");
}
