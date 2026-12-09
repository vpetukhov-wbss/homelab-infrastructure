namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

// Source is the agent's name for the CI snapshot; Release, when there is one, the name of the deployer's reading
// in the same samples. PublishesFailures is false for a private repository: only what a visitor could see anyway
// (successful runs, the commit that went live) is published.
internal sealed record ApprovedPipeline(string Alias, string Source, string? Release, bool PublishesFailures);

internal sealed record PipelineNode(string AgentId, string Alias, IReadOnlyList<ApprovedPipeline> Pipelines);

internal sealed class PipelineCatalog
{
    private const int MaxPipelines = 16;
    private static readonly string[] ServiceSections =
        ["Dashboard:PublicServices", "Dashboard:PublicApplications", "Dashboard:PublicReleases"];

    public PipelineCatalog(PublicCatalog publicCatalog, IConfiguration configuration)
    {
        var nodes = publicCatalog.Nodes.ToDictionary(node => node.Alias, StringComparer.Ordinal);
        var entries = configuration.GetSection("Dashboard:PublicPipelines").GetChildren().Take(MaxPipelines + 1).ToArray();
        if (entries.Length > MaxPipelines)
        {
            throw InvalidCatalog();
        }

        // Nothing a visitor reads may be a name that stays private: an agent, a collector source.
        var privateAliases = configuration.GetSection("Telemetry:Agents").GetChildren().Select(item => item.Key)
            .Concat(publicCatalog.Nodes.Select(node => node.AgentId))
            .Concat(ServiceSections.SelectMany(name => configuration.GetSection(name).GetChildren())
                .Select(item => item["Source"]).OfType<string>())
            .Concat(entries.SelectMany(entry => new[] { entry["Source"], entry["Release"] }).OfType<string>())
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
        var selected = new HashSet<(string AgentId, string Source)>();
        var approved = new List<(PublicNode Node, ApprovedPipeline Pipeline)>(entries.Length);
        foreach (var entry in entries)
        {
            if (!PublicCatalog.IsAlias(entry.Key) || privateAliases.Contains(entry.Key)
                || entry["Node"] is not { } alias || !nodes.TryGetValue(alias, out var node)
                || entry["Source"] is not { } source || !PublicCatalog.IsAlias(source)
                || (entry["Release"] is { } release && !PublicCatalog.IsAlias(release))
                || !selected.Add((node.AgentId, source)))
            {
                throw InvalidCatalog();
            }

            approved.Add((node, new ApprovedPipeline(entry.Key, source, entry["Release"], PublishesFailures(entry))));
        }

        Nodes = approved.GroupBy(item => item.Node)
            .OrderBy(group => group.Key.Alias, StringComparer.Ordinal)
            .Select(group => new PipelineNode(group.Key.AgentId, group.Key.Alias,
                group.Select(item => item.Pipeline).OrderBy(pipeline => pipeline.Alias, StringComparer.Ordinal).ToArray()))
            .ToArray();
    }

    public IReadOnlyList<PipelineNode> Nodes { get; }

    private static bool PublishesFailures(IConfigurationSection entry) => entry["Detail"] switch
    {
        "all" => true,
        "releases" => false,
        _ => throw InvalidCatalog(),
    };

    private static InvalidOperationException InvalidCatalog() =>
        new("Dashboard pipelines require valid public aliases, approved nodes, a collector source and a detail level.");
}
