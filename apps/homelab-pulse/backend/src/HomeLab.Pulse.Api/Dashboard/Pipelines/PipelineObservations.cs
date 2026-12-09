using System.Text.Json;
using HomeLab.Pulse.Api.Telemetry.Persistence;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

internal sealed record PipelineObservation(DateTimeOffset EffectiveAt, DateTimeOffset? ObservedAt, string Status, JsonElement Reading);

// The newest reading of the CI snapshot and of the deployer's state: each from the newest of the last samples that has it.
internal sealed record PipelineReport(PipelineObservation? Ci, PipelineObservation? Release);

internal sealed class PipelineObservations(TelemetryDbContext database)
{
    // A reading older than the freshness window is stale whichever sample it came from.
    private const int MaxRecentSamples = 16;

    public async Task<Dictionary<string, PipelineReport>> ReadAsync(
        PipelineNode node, DateTimeOffset now, CancellationToken cancellationToken)
    {
        var history = database.Database.SqlQuery<PipelineSample>($"""
            SELECT s."ObservedAtUtcTicks", json_object(
                'pipelines', json_extract(s."Payload", '$.values.pipelines'),
                'releases', json_extract(s."Payload", '$.values.releases')
            ) AS "Readings"
            FROM (
                SELECT "ObservedAtUtcTicks", "ReceivedAtUtcTicks", "SampleId", "Payload"
                FROM "TelemetrySamples"
                WHERE "AgentId" = {node.AgentId} AND "ObservedAtUtcTicks" <= {now.UtcTicks}
                ORDER BY "ObservedAtUtcTicks" DESC, "ReceivedAtUtcTicks" DESC, "SampleId" DESC
                LIMIT {MaxRecentSamples}
            ) AS s
            ORDER BY s."ObservedAtUtcTicks" DESC, s."ReceivedAtUtcTicks" DESC, s."SampleId" DESC
            """);
        var reports = node.Pipelines.ToDictionary(pipeline => pipeline.Alias, _ => new PipelineReport(null, null), StringComparer.Ordinal);
        await foreach (var sample in history.AsAsyncEnumerable().WithCancellation(cancellationToken))
        {
            if (Complete(node, reports))
            {
                break;
            }

            var envelopeAt = new DateTimeOffset(sample.ObservedAtUtcTicks, TimeSpan.Zero);
            using var json = JsonDocument.Parse(sample.Readings);
            foreach (var pipeline in node.Pipelines)
            {
                var report = reports[pipeline.Alias];
                reports[pipeline.Alias] = new PipelineReport(
                    report.Ci ?? Read(json.RootElement, "pipelines", pipeline.Source, envelopeAt),
                    report.Release ?? (pipeline.Release is null ? null : Read(json.RootElement, "releases", pipeline.Release, envelopeAt)));
            }
        }

        return reports;
    }

    private static bool Complete(PipelineNode node, Dictionary<string, PipelineReport> reports) =>
        node.Pipelines.All(pipeline => reports[pipeline.Alias] is { Ci: not null } report
            && (pipeline.Release is null || report.Release is not null));

    private static PipelineObservation? Read(JsonElement sample, string section, string alias, DateTimeOffset envelopeAt)
    {
        var reading = HostTelemetry.Property(HostTelemetry.Property(sample, section), alias);
        var status = HostTelemetry.Property(reading, "status");
        var state = status.ValueKind == JsonValueKind.String ? status.GetString() : null;
        if (state is not ("available" or "unavailable" or "stale"))
        {
            return null;
        }

        var timestamp = HostTelemetry.Property(reading, "observedAt");
        if (timestamp.ValueKind == JsonValueKind.String && timestamp.TryGetDateTimeOffset(out var observedAt) && observedAt <= envelopeAt)
        {
            return new PipelineObservation(observedAt, observedAt, state, reading.Clone());
        }

        // A snapshot the agent could not read at all has no time of its own: it is as old as the sample.
        return state == "unavailable" && timestamp.ValueKind == JsonValueKind.Undefined
            ? new PipelineObservation(envelopeAt, null, state, default) : null;
    }

    private sealed record PipelineSample(long ObservedAtUtcTicks, string Readings);
}
