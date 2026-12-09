namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

internal sealed record PipelinesProjectionResult(IReadOnlyList<PipelineView> Pipelines, DateTimeOffset? FreshUntil);

internal sealed class PipelinesProjection(PipelineCatalog catalog, PipelineObservations observations)
{
    // The agent looks every 15 seconds and the producer before it as often.
    private static readonly TimeSpan Freshness = HostTelemetry.Freshness;

    public async Task<PipelinesProjectionResult> ReadAsync(DateTimeOffset now, CancellationToken cancellationToken)
    {
        var views = new List<PipelineView>();
        DateTimeOffset? freshUntil = null;
        foreach (var node in catalog.Nodes)
        {
            var reports = await observations.ReadAsync(node, now, cancellationToken);
            foreach (var pipeline in node.Pipelines)
            {
                var report = reports[pipeline.Alias];
                views.Add(View(node, pipeline, report, now));
                foreach (var deadline in new[] { Deadline(report.Ci, now), Deadline(report.Release, now) })
                {
                    if (deadline is { } at && (freshUntil is null || at < freshUntil))
                    {
                        freshUntil = at;
                    }
                }
            }
        }

        return new PipelinesProjectionResult(views.OrderBy(view => view.Alias, StringComparer.Ordinal).ToArray(), freshUntil);
    }

    private static PipelineView View(PipelineNode node, ApprovedPipeline pipeline, PipelineReport report, DateTimeOffset now)
    {
        var status = StatusOf(report.Ci, now);
        var ci = status == "available" ? PipelineMetrics.Ci(report.Ci!.Reading, pipeline.PublishesFailures) : null;
        var deploy = StatusOf(report.Release, now) == "available"
            ? PipelineMetrics.Deploy(report.Release!.Reading, pipeline.PublishesFailures) : null;
        return new PipelineView
        {
            Alias = pipeline.Alias,
            Node = node.Alias,
            // A reading that does not hold what the contract says is no reading.
            Status = status == "available" && ci is null ? "unavailable" : status,
            ObservedAt = report.Ci?.ObservedAt,
            State = PipelineMetrics.Headline(ci, deploy),
            Ci = ci,
            Deploy = deploy,
        };
    }

    private static string StatusOf(PipelineObservation? observation, DateTimeOffset now) =>
        observation is null ? "unknown"
        : observation.Status == "stale" || now - observation.EffectiveAt >= Freshness ? "stale"
        : observation.Status;

    // When a reading that is fresh now turns stale.
    private static DateTimeOffset? Deadline(PipelineObservation? observation, DateTimeOffset now) =>
        observation is { Status: "available" or "unavailable" } && observation.EffectiveAt + Freshness is var deadline && deadline > now
            ? deadline : null;
}
