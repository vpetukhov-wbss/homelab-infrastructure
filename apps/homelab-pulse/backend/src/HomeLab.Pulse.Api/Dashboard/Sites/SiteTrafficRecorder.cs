using System.Globalization;
using System.Text.Json;
using HomeLab.Pulse.Api.Telemetry.Persistence;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// Takes the edge's count of the visits out of an accepted sample: the minutes and the countries to tables of their
// own, the requests of the last minute one by one only to memory. The counter sends each count again and again,
// every time with all of it so far, so here a count only ever grows.
internal sealed partial class SiteTrafficRecorder(
    SiteCatalog catalog, SiteReadings readings, TelemetryDbContext database, ILogger<SiteTrafficRecorder> logger)
{
    public const string Section = "visits";

    // As for the checks: the receiver accepts samples from this far back, and from this far ahead of its own clock.
    private static readonly TimeSpan Oldest = TimeSpan.FromDays(7);
    private static readonly TimeSpan Newest = TimeSpan.FromMinutes(5);
    private static readonly int Epoch = DateOnly.FromDateTime(DateTime.UnixEpoch).DayNumber;

    // Never fails the sample it came with: a minute that could not be written comes again with the next ones.
    public async Task RecordAsync(SiteSample sample, CancellationToken cancellationToken)
    {
        // The contract has the sites, and the time they were counted at, only in a reading that is available.
        if (sample.AgentId != catalog.Counter
            || HostTelemetry.Property(sample.Values, Section) is not { ValueKind: JsonValueKind.Object } section
            || HostTelemetry.Property(section, "sites") is not { ValueKind: JsonValueKind.Object } sites)
        {
            return;
        }

        var minutes = new List<SiteTraffic>();
        var countries = new List<SiteVisitCountry>();
        foreach (var site in catalog.Sites.Where(site => site.IsCounted))
        {
            if (HostTelemetry.Property(sites, site.Alias) is { ValueKind: JsonValueKind.Object } reading)
            {
                minutes.AddRange(Minutes(site.Alias, reading, sample.ReceivedAt));
                countries.AddRange(Countries(site.Alias, reading, sample.ReceivedAt));
                readings.Record(site.Alias, Requests(reading, sample.ReceivedAt), sample.ReceivedAt);
            }
        }

        var observedAt = section.GetProperty("observedAt").GetDateTimeOffset();
        try
        {
            await StoreAsync(Counted(observedAt, sample.ReceivedAt), minutes, countries, cancellationToken);
        }
        catch (Exception exception) when (exception is SqliteException or DbUpdateException)
        {
            // What was not written is not tried again with the next section of the same sample.
            database.ChangeTracker.Clear();
            LogStoreFailed(logger, exception.GetType().Name);
        }

        readings.Counted(observedAt < sample.ReceivedAt ? observedAt : sample.ReceivedAt);
    }

    private static long? Counted(DateTimeOffset observedAt, DateTimeOffset receivedAt) =>
        observedAt >= receivedAt - Oldest && observedAt <= receivedAt + Newest
            ? observedAt.ToUnixTimeSeconds() / 60 * 60 : null;

    private static IEnumerable<SiteTraffic> Minutes(string alias, JsonElement reading, DateTimeOffset receivedAt)
    {
        foreach (var item in Items(reading, "minutes"))
        {
            var at = item.GetProperty("at").GetDateTimeOffset();
            if (at >= receivedAt - Oldest && at <= receivedAt + Newest)
            {
                yield return new SiteTraffic
                {
                    Site = alias,
                    Minute = at.ToUnixTimeSeconds(),
                    Answered = item.GetProperty("answered").GetInt32(),
                    Moved = item.GetProperty("moved").GetInt32(),
                    Missing = item.GetProperty("missing").GetInt32(),
                    Failed = item.GetProperty("failed").GetInt32(),
                    People = item.GetProperty("people").GetInt32(),
                    Bots = item.GetProperty("bots").GetInt32(),
                    Own = item.GetProperty("own").GetInt32(),
                };
            }
        }
    }

    private static IEnumerable<SiteVisitCountry> Countries(string alias, JsonElement reading, DateTimeOffset receivedAt)
    {
        var oldest = SiteDay.Of((receivedAt - Oldest).ToUnixTimeSeconds());
        var newest = SiteDay.Of((receivedAt + Newest).ToUnixTimeSeconds());
        foreach (var item in Items(reading, "days"))
        {
            var day = DateOnly.ParseExact(item.GetProperty("date").GetString()!, "yyyy-MM-dd", CultureInfo.InvariantCulture)
                .DayNumber - Epoch;
            if (day < oldest || day > newest)
            {
                continue;
            }

            foreach (var country in item.GetProperty("countries").EnumerateObject())
            {
                yield return new SiteVisitCountry { Site = alias, Day = day, Country = country.Name, People = country.Value.GetInt32() };
            }
        }
    }

    private static SiteRequestView[] Requests(JsonElement reading, DateTimeOffset receivedAt) =>
        Items(reading, "requests")
            .Select(item => new SiteRequestView(
                item.GetProperty("at").GetDateTimeOffset(),
                item.GetProperty("result").GetString()!,
                HostTelemetry.Number(item, "ms"),
                item.GetProperty("from").GetString()!,
                item.GetProperty("visit").GetBoolean(),
                HostTelemetry.Property(item, "country") is { ValueKind: JsonValueKind.String } country ? country.GetString() : null))
            .Where(request => request.At <= receivedAt + Newest)
            .ToArray();

    private static IEnumerable<JsonElement> Items(JsonElement reading, string key)
    {
        if (HostTelemetry.Property(reading, key) is { ValueKind: JsonValueKind.Array } items)
        {
            foreach (var item in items.EnumerateArray())
            {
                yield return item;
            }
        }
    }

    // One write transaction: the minutes and the days made from them belong together.
    private async Task StoreAsync(
        long? counted, List<SiteTraffic> minutes, List<SiteVisitCountry> countries, CancellationToken cancellationToken)
    {
        if (counted is null && minutes.Count == 0 && countries.Count == 0)
        {
            return;
        }

        await using var transaction = await database.Database.BeginTransactionAsync(cancellationToken);
        if (counted is { } minute && await database.SiteCountedMinutes.FindAsync([minute], cancellationToken) is null)
        {
            database.SiteCountedMinutes.Add(new SiteCountedMinute { Minute = minute });
        }

        var days = new HashSet<(string Site, int Day)>();
        foreach (var site in minutes.GroupBy(item => item.Site, StringComparer.Ordinal))
        {
            var (first, last) = (site.Min(item => item.Minute), site.Max(item => item.Minute));
            var known = await database.SiteTraffic
                .Where(item => item.Site == site.Key && item.Minute >= first && item.Minute <= last)
                .ToDictionaryAsync(item => item.Minute, cancellationToken);
            foreach (var sent in site)
            {
                if (known.TryGetValue(sent.Minute, out var row))
                {
                    row.Merge(sent);
                }
                else
                {
                    database.SiteTraffic.Add(sent);
                    known[sent.Minute] = sent;
                }

                days.Add((site.Key, SiteDay.Of(sent.Minute)));
            }
        }

        foreach (var day in countries.GroupBy(item => (item.Site, item.Day)))
        {
            var known = await database.SiteVisitCountries
                .Where(item => item.Site == day.Key.Site && item.Day == day.Key.Day)
                .ToDictionaryAsync(item => item.Country, StringComparer.Ordinal, cancellationToken);
            foreach (var sent in day)
            {
                if (known.TryGetValue(sent.Country, out var row))
                {
                    row.People = Math.Max(row.People, sent.People);
                }
                else
                {
                    database.SiteVisitCountries.Add(sent);
                    known[sent.Country] = sent;
                }
            }
        }

        await database.SaveChangesAsync(cancellationToken);
        foreach (var (site, day) in days)
        {
            await SumAsync(site, day, cancellationToken);
        }

        await database.SaveChangesAsync(cancellationToken);
        await transaction.CommitAsync(cancellationToken);
    }

    // The day from all of its minutes: one that came late changes it as much as a new one.
    private async Task SumAsync(string site, int day, CancellationToken cancellationToken)
    {
        var first = day * SiteDay.Seconds;
        var rows = await database.SiteTraffic.AsNoTracking()
            .Where(item => item.Site == site && item.Minute >= first && item.Minute < first + SiteDay.Seconds)
            .OrderBy(item => item.Minute)
            .ToListAsync(cancellationToken);
        var summed = await database.SiteTrafficDays.FindAsync([site, day], cancellationToken);
        if (summed is null)
        {
            summed = new SiteTrafficDay { Site = site, Day = day };
            database.SiteTrafficDays.Add(summed);
        }

        // The first of the busiest, if two were as busy.
        var busiest = rows.Aggregate((SiteTraffic?)null, (best, row) => best is null || row.Requests > best.Requests ? row : best);
        summed.Requests = rows.Sum(row => row.Requests);
        summed.People = rows.Sum(row => row.People);
        summed.Bots = rows.Sum(row => row.Bots);
        summed.Own = rows.Sum(row => row.Own);
        summed.BusiestRequests = busiest?.Requests ?? 0;
        summed.BusiestMinute = busiest?.Minute ?? first;
    }

    [LoggerMessage(Level = LogLevel.Warning, Message = "The visits to the sites could not be stored ({Error}); they come again.")]
    private static partial void LogStoreFailed(ILogger logger, string error);
}
