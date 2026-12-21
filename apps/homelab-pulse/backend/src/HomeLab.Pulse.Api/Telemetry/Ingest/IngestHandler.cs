using System.Text.Json;
using System.Text.Json.Nodes;
using HomeLab.Pulse.Api.Dashboard.Sites;
using HomeLab.Pulse.Api.Telemetry.Persistence;

namespace HomeLab.Pulse.Api.Telemetry.Ingest;

internal sealed class IngestHandler(
    TelemetryValidator validator, ITelemetryStore store, SiteRecorder sites, TimeProvider clock)
{
    private static readonly JsonDocumentOptions JsonOptions = new()
    {
        AllowDuplicateProperties = false,
        MaxDepth = 32,
    };

    public async Task<IngestResult> HandleAsync(string agentId, ReadOnlyMemory<byte> body, CancellationToken cancellationToken)
    {
        var receivedAt = clock.GetUtcNow();
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(body, JsonOptions);
        }
        catch (JsonException)
        {
            return IngestResult.InvalidJson;
        }

        using (document)
        {
            if (!validator.TryReadSample(document.RootElement, receivedAt, out var sampleId, out var observedAt))
            {
                return IngestResult.InvalidSample;
            }

            var sample = new TelemetrySample(
                agentId, sampleId, observedAt.UtcTicks, receivedAt.UtcTicks, WithoutSites(document.RootElement));
            if (!await store.TrySaveAsync(sample, cancellationToken))
            {
                return IngestResult.StorageUnavailable;
            }

            await sites.RecordAsync(
                new SiteSample(agentId, observedAt, receivedAt, document.RootElement.GetProperty("values")), cancellationToken);
            return IngestResult.Accepted;
        }
    }

    // The site sections have tables of their own. Kept in every raw sample for a week as well, with each check
    // four times, they would take half as much again as everything else.
    private static string WithoutSites(JsonElement root)
    {
        var values = root.GetProperty("values");
        if (!values.TryGetProperty(SiteRecorder.ChecksSection, out _) && !values.TryGetProperty(SiteRecorder.ContainersSection, out _))
        {
            return root.GetRawText();
        }

        var sample = JsonObject.Create(root)!;
        var kept = sample["values"]!.AsObject();
        kept.Remove(SiteRecorder.ChecksSection);
        kept.Remove(SiteRecorder.ContainersSection);
        return sample.ToJsonString();
    }
}
