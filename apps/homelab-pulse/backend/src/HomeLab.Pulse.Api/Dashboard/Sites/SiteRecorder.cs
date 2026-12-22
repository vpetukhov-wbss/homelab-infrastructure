using System.Text.Json;
using HomeLab.Pulse.Api.Telemetry.Persistence;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// Takes the two site sections out of an accepted sample. The checks go to tables of their own, each once however
// often it is delivered; the containers' readings only to memory.
internal sealed partial class SiteRecorder(
    SiteCatalog catalog, SiteReadings readings, TelemetryDbContext database, ILogger<SiteRecorder> logger)
{
    public const string ChecksSection = "sites";
    public const string ContainersSection = "siteContainers";

    // The receiver accepts samples from this far back, and from this far ahead of its own clock.
    private static readonly TimeSpan OldestCheck = TimeSpan.FromDays(7);
    private static readonly TimeSpan NewestCheck = TimeSpan.FromMinutes(5);

    // Never fails the sample it came with: a check that could not be written comes again with the next three samples.
    public async Task RecordAsync(SiteSample sample, CancellationToken cancellationToken)
    {
        RecordContainers(sample);
        if (sample.AgentId != catalog.Checker
            || HostTelemetry.Property(HostTelemetry.Property(sample.Values, ChecksSection), ChecksSection)
                is not { ValueKind: JsonValueKind.Object } sites)
        {
            return;
        }

        var checks = new List<SiteCheck>();
        foreach (var site in catalog.Sites)
        {
            if (HostTelemetry.Property(sites, site.Alias) is { ValueKind: JsonValueKind.Object } reading)
            {
                checks.AddRange(ReadChecks(site, reading, sample.ReceivedAt));
            }
        }

        try
        {
            if (checks.Count > 0 && await StoreAsync(checks, cancellationToken))
            {
                readings.ChecksChanged();
            }
        }
        catch (Exception exception) when (exception is SqliteException or DbUpdateException)
        {
            // What was not written is not tried again with the next section of the same sample.
            database.ChangeTracker.Clear();
            LogStoreFailed(logger, exception.GetType().Name);
        }
    }

    private IEnumerable<SiteCheck> ReadChecks(ApprovedSite site, JsonElement reading, DateTimeOffset receivedAt)
    {
        var checks = new List<(SiteCheck Check, SiteCheckView View)>();
        foreach (var item in HostTelemetry.Property(reading, "checks").EnumerateArray())
        {
            var at = item.GetProperty("at").GetDateTimeOffset();
            if (at >= receivedAt - OldestCheck && at <= receivedAt + NewestCheck
                && checks.TrueForAll(known => known.Check.At != at.ToUnixTimeSeconds()))
            {
                checks.Add(ReadCheck(site.Alias, at, item));
            }
        }

        if (checks.Count > 0)
        {
            var expires = HostTelemetry.Property(reading, "certificateExpiresAt");
            readings.Record(site.Alias, checks.MaxBy(item => item.Check.At).View,
                expires.ValueKind == JsonValueKind.String ? expires.GetDateTimeOffset() : null);
        }

        return checks.Select(item => item.Check);
    }

    private static (SiteCheck Check, SiteCheckView View) ReadCheck(string alias, DateTimeOffset at, JsonElement item)
    {
        var edge = item.GetProperty("edge");
        var direct = HostTelemetry.Property(item, "direct");
        var directMilliseconds = HostTelemetry.Number(direct, "totalMs");
        var failure = Failure(edge.GetProperty("result").GetString(), directMilliseconds is not null);
        // The contract has all four with an answer, and none without.
        var parts = failure == SiteFailure.None
            ? new SiteCheckParts(edge.GetProperty("connectMs").GetDouble(), edge.GetProperty("tlsMs").GetDouble(),
                edge.GetProperty("waitMs").GetDouble(), edge.GetProperty("downloadMs").GetDouble(),
                HostTelemetry.Number(edge, "lookupMs"))
            : null;
        double? milliseconds = parts is null ? null : parts.Connect + parts.Encrypt + parts.Wait + parts.Download;
        var check = new SiteCheck
        {
            Site = alias,
            At = at.ToUnixTimeSeconds(),
            Failure = failure,
            Microseconds = Microseconds(milliseconds),
            DirectMicroseconds = Microseconds(directMilliseconds),
        };
        return (check, new SiteCheckView(at, SiteTime.Milliseconds(check.Microseconds), parts, directMilliseconds));
    }

    // The same page was asked twice, through the edge and straight from the app: together they say where it broke.
    private static SiteFailure Failure(string? result, bool appAnswers) => result switch
    {
        "ok" => SiteFailure.None,
        "certificate" => SiteFailure.Certificate,
        "unreachable" => SiteFailure.Edge,
        _ => appAnswers ? SiteFailure.Path : SiteFailure.App,
    };

    private static int? Microseconds(double? milliseconds) =>
        milliseconds is { } value ? (int)Math.Round(value * 1000) : null;

    // One write transaction: the checks, the days they count in and the outages they show belong together.
    // Microsoft.Data.Sqlite begins it IMMEDIATE, so what is read here is still so when it is written.
    private async Task<bool> StoreAsync(List<SiteCheck> checks, CancellationToken cancellationToken)
    {
        var isNew = false;
        await using var transaction = await database.Database.BeginTransactionAsync(cancellationToken);
        foreach (var site in checks.GroupBy(check => check.Site, StringComparer.Ordinal))
        {
            var oldest = site.Min(check => check.At);
            var known = await database.SiteChecks
                .Where(check => check.Site == site.Key && check.At >= oldest)
                .Select(check => check.At)
                .ToListAsync(cancellationToken);
            var added = site.Where(check => !known.Contains(check.At)).OrderBy(check => check.At).ToArray();
            if (added.Length > 0)
            {
                isNew = true;
                database.SiteChecks.AddRange(added);
                await CountAsync(site.Key, added, cancellationToken);
                await database.SaveChangesAsync(cancellationToken);
                await FindBreaksAsync(site.Key, added[0].At, cancellationToken);
            }
        }

        await database.SaveChangesAsync(cancellationToken);
        await transaction.CommitAsync(cancellationToken);
        return isNew;
    }

    private async Task CountAsync(string site, SiteCheck[] added, CancellationToken cancellationToken)
    {
        foreach (var checks in added.GroupBy(check => SiteDay.Of(check.At)))
        {
            var day = await database.SiteDays.FindAsync([site, checks.Key], cancellationToken);
            if (day is null)
            {
                day = new SiteDay { Site = site, Day = checks.Key, FirstAt = checks.First().At };
                database.SiteDays.Add(day);
            }

            foreach (var check in checks)
            {
                day.Count(check);
            }
        }
    }

    // Everything from the earliest new check on is found again: a check that comes late, when the agent sends what
    // it kept while the receiver was away, may close a silence or split an outage.
    private async Task FindBreaksAsync(string site, long from, CancellationToken cancellationToken)
    {
        var previous = await database.SiteChecks.AsNoTracking()
            .Where(check => check.Site == site && check.At < from)
            .OrderByDescending(check => check.At)
            .FirstOrDefaultAsync(cancellationToken);
        var start = previous?.At ?? from;
        await database.SiteBreaks.Where(item => item.Site == site && item.StartedAt >= start)
            .ExecuteDeleteAsync(cancellationToken);
        var open = await database.SiteBreaks
            .Where(item => item.Site == site && item.Cause != SiteFailure.None
                && item.StartedAt < start && item.LastFailedAt >= start)
            .FirstOrDefaultAsync(cancellationToken);
        if (open is not null)
        {
            open.LastFailedAt = start;
            open.EndedAt = null;
        }

        var checks = await database.SiteChecks.AsNoTracking()
            .Where(check => check.Site == site && check.At >= from)
            .OrderBy(check => check.At)
            .ToListAsync(cancellationToken);
        database.SiteBreaks.AddRange(SiteBreak.Fold(previous, open, checks));
    }

    private void RecordContainers(SiteSample sample)
    {
        if (HostTelemetry.Property(HostTelemetry.Property(sample.Values, ContainersSection), "containers")
            is not { ValueKind: JsonValueKind.Object } containers)
        {
            return;
        }

        foreach (var container in catalog.Sites.SelectMany(site => site.Containers)
            .Where(container => container.AgentId == sample.AgentId).DistinctBy(container => container.Source))
        {
            if (HostTelemetry.Property(containers, container.Source) is { ValueKind: JsonValueKind.Object } reading)
            {
                readings.Record(container, new SiteContainerReading
                {
                    At = sample.ObservedAt,
                    State = reading.GetProperty("state").GetString()!,
                    Restarts = HostTelemetry.Bytes(reading, "restartCount"),
                    StartedAt = Time(reading, "startedAt"),
                    CreatedAt = Time(reading, "createdAt"),
                    Version = HostTelemetry.Property(reading, "version") is { ValueKind: JsonValueKind.String } version
                        ? version.GetString() : null,
                    MemoryUsedBytes = Memory(reading, "memoryUsageBytes"),
                    MemoryLimitBytes = Memory(reading, "memoryLimitBytes"),
                    CpuCores = HostTelemetry.Number(reading, "cpuUsageCores"),
                    CpuLimitCores = HostTelemetry.Number(reading, "cpuLimitCores"),
                });
            }
        }
    }

    private static long? Memory(JsonElement reading, string key) =>
        HostTelemetry.Bytes(reading, key) is { } bytes and <= HostTelemetry.ImplausibleMemoryBytes ? bytes : null;

    private static DateTimeOffset? Time(JsonElement reading, string key) =>
        HostTelemetry.Property(reading, key) is { ValueKind: JsonValueKind.String } value ? value.GetDateTimeOffset() : null;

    [LoggerMessage(Level = LogLevel.Warning, Message = "The checks of the sites could not be stored ({Error}); they come again.")]
    private static partial void LogStoreFailed(ILogger logger, string error);
}
