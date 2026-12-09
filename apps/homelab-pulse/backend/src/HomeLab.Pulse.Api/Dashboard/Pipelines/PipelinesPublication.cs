using System.Text.Json;
using HomeLab.Pulse.Api.Dashboard.Realtime;
using HomeLab.Pulse.Api.Telemetry.Persistence;

namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

internal sealed record PublishedPipelines(byte[] State, PipelinesSnapshot Snapshot, DateTimeOffset? ExpiresAt);

internal sealed class PipelinesPublication(TelemetryStorageSettings storage, PulseBroadcastWorker broadcasts)
{
    private readonly string _path = storage.DatabasePath + ".pipelines.json";
    private PublishedPipelines? _current;

    public PublishedPipelines? Current => Volatile.Read(ref _current);

    // Published when what is shown changes, and so on each new look at GitHub while it is read.
    public async Task PublishAsync(PipelinesProjectionResult projection, DateTimeOffset now, CancellationToken cancellationToken)
    {
        var state = JsonSerializer.SerializeToUtf8Bytes(projection.Pipelines, JsonSerializerOptions.Web);
        var expiry = projection.FreshUntil + PipelinesWorker.Frequency;
        if (Current is { } existing && state.AsSpan().SequenceEqual(existing.State))
        {
            if (existing.ExpiresAt != expiry)
            {
                Volatile.Write(ref _current, existing with { ExpiresAt = expiry });
            }

            return;
        }

        var snapshot = new PipelinesSnapshot { SchemaVersion = 1, PublishedAt = now, GeneratedAt = now, Pipelines = projection.Pipelines };
        await DashboardSnapshotFile.ReplaceAsync(_path, JsonSerializer.SerializeToUtf8Bytes(snapshot, JsonSerializerOptions.Web), cancellationToken);
        Volatile.Write(ref _current, new PublishedPipelines(state, snapshot, expiry));
        broadcasts.Publish(snapshot);
    }
}
