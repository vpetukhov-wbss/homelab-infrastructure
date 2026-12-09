using System.Text.Json;
using System.Text.Json.Serialization;

namespace HomeLab.Pulse.Api.Dashboard.Services;

internal enum ApplicationProblem
{
    None,
    Degraded,
    Down,
}

internal sealed record ApplicationMetrics
{
    public required int ExpectedContainers { get; init; }
    public long? Containers { get; init; }
    public long? RunningContainers { get; init; }
    public long? PausedContainers { get; init; }
    public long? UnhealthyContainers { get; init; }
    public long? RestartCount { get; init; }
    public long? MemoryUsageBytes { get; init; }
    public double? CpuUsageCores { get; init; }

    // Only what two readings in a row agree on, so a deploy replacing containers raises nothing.
    [JsonIgnore]
    public ApplicationProblem Problem { get; init; }

    internal static ApplicationMetrics From(JsonElement latest, JsonElement previous, bool comparable, int expectedContainers)
    {
        var current = Judge(latest, expectedContainers);
        var earlier = comparable ? Judge(previous, expectedContainers) : ApplicationProblem.None;
        var cpu = HostTelemetry.Number(latest, "cpuUsageCores");
        return new ApplicationMetrics
        {
            ExpectedContainers = expectedContainers,
            Containers = HostTelemetry.Bytes(latest, "containers"),
            RunningContainers = HostTelemetry.Bytes(latest, "running"),
            PausedContainers = HostTelemetry.Bytes(latest, "paused"),
            UnhealthyContainers = HostTelemetry.Bytes(latest, "unhealthy"),
            RestartCount = HostTelemetry.Bytes(latest, "restartCount"),
            MemoryUsageBytes = HostTelemetry.Bytes(latest, "memoryUsageBytes"),
            CpuUsageCores = cpu >= 0 ? cpu : null,
            Problem = (ApplicationProblem)Math.Min((int)current, (int)earlier),
        };
    }

    // Paused containers count as present: a backup pauses writers for a moment.
    private static ApplicationProblem Judge(JsonElement reading, int expectedContainers)
    {
        if (HostTelemetry.Bytes(reading, "running") is not { } running || HostTelemetry.Bytes(reading, "paused") is not { } paused)
        {
            return ApplicationProblem.None;
        }

        if (running + paused == 0)
        {
            return ApplicationProblem.Down;
        }

        return running + paused < expectedContainers || HostTelemetry.Bytes(reading, "unhealthy") > 0
            ? ApplicationProblem.Degraded : ApplicationProblem.None;
    }
}

internal sealed record ReleaseEvent(DateTimeOffset At, string Event, string Commit, string? Reason);

internal sealed record ReleaseMetrics
{
    private static readonly HashSet<string> States = new(
        ["live", "deploying", "waiting", "auth-failed", "ci-failed", "refused", "rolled-back", "rollback-failed"],
        StringComparer.Ordinal);
    private static readonly HashSet<string> EventNames = new(
        ["deployed", "refused", "ci-failed", "rolled-back", "rollback-failed"], StringComparer.Ordinal);
    private static readonly HashSet<string> Reasons = new(["unsigned", "untrusted-key", "not-descendant"], StringComparer.Ordinal);
    private const int PublishedEvents = 4;

    public string? Commit { get; init; }
    public DateTimeOffset? ReleasedAt { get; init; }
    public DateTimeOffset? CheckedAt { get; init; }
    public string? State { get; init; }
    public string? Candidate { get; init; }
    public required IReadOnlyList<ReleaseEvent> Events { get; init; }

    // The deployer's state even where it is not published: the overdue check needs it.
    [JsonIgnore]
    public string? DeployerState { get; init; }

    // Without publishFailures only successful releases are published: no refusals, failed CI,
    // rollbacks or candidate commits (a private repository's business).
    internal static ReleaseMetrics From(JsonElement latest, bool publishFailures)
    {
        var commit = ShortCommit(latest, "commit");
        var state = Word(latest, "state", States);
        var published = publishFailures ? state : null;
        return new ReleaseMetrics
        {
            Commit = commit,
            ReleasedAt = commit is null ? null : Time(latest, "releasedAt"),
            CheckedAt = Time(latest, "checkedAt"),
            State = published,
            Candidate = published is null or "live" ? null : ShortCommit(latest, "candidate"),
            Events = ReadEvents(latest, publishFailures),
            DeployerState = state,
        };
    }

    private static List<ReleaseEvent> ReadEvents(JsonElement latest, bool publishFailures)
    {
        var events = new List<ReleaseEvent>();
        var items = HostTelemetry.Property(latest, "events");
        if (items.ValueKind != JsonValueKind.Array)
        {
            return events;
        }

        foreach (var item in items.EnumerateArray())
        {
            var name = Word(item, "event", EventNames);
            if (name is null || Time(item, "at") is not { } at || ShortCommit(item, "commit") is not { } commit
                || (!publishFailures && name != "deployed"))
            {
                continue;
            }

            events.Add(new ReleaseEvent(at, name, commit, name == "refused" ? Word(item, "reason", Reasons) : null));
            // Counted after the filter: hidden failures leave no gap among the releases.
            if (events.Count == PublishedEvents)
            {
                break;
            }
        }

        return events;
    }

    internal static string? Word(JsonElement source, string name, HashSet<string> allowed)
    {
        var value = HostTelemetry.Property(source, name);
        return value.ValueKind == JsonValueKind.String && value.GetString() is { } word && allowed.Contains(word) ? word : null;
    }

    internal static string? ShortCommit(JsonElement source, string name)
    {
        var value = HostTelemetry.Property(source, name);
        return value.ValueKind == JsonValueKind.String && value.GetString() is { Length: 7 } text
            && text.All(char.IsAsciiHexDigitLower) ? text : null;
    }

    internal static DateTimeOffset? Time(JsonElement source, string name)
    {
        var value = HostTelemetry.Property(source, name);
        return value.ValueKind == JsonValueKind.String && value.TryGetDateTimeOffset(out var at) ? at : null;
    }
}
