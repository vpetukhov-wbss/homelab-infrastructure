using HomeLab.Pulse.Api.Telemetry.Persistence;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// What only a site's own screen shows, as the owner sees it.
internal sealed class SiteDetails(SiteCatalog catalog, SiteReadings readings, TelemetryDbContext database, TimeProvider clock)
{
    private const int ListedDays = 90;
    private const int ListedOutages = 10;
    private const long HourSeconds = 3600;
    // Four whole weeks: every hour of every day of the week four times.
    private const int ListedHours = 28 * 24;
    private const int CountryDays = 7;
    private static readonly int Epoch = DateOnly.FromDateTime(DateTime.UnixEpoch).DayNumber;

    // The borders of the steps the answer times are counted in, in milliseconds: each about half as much again as
    // the one before, so that a page of 5 ms and one of 2 s can be read on the same drawing.
    private static readonly int[] Edges = [5, 8, 11, 17, 25, 38, 57, 85, 130, 190, 290, 430, 650, 1000, 2000];

    public async Task<SiteDetail> ReadAsync(ApprovedSite site, CancellationToken cancellationToken)
    {
        var now = clock.GetUtcNow();
        var today = SiteDay.Of(now.ToUnixTimeSeconds());
        var days = await database.SiteDays.AsNoTracking().Where(day => day.Site == site.Alias && day.Day <= today)
            .OrderBy(day => day.Day).ToListAsync(cancellationToken);
        var breaks = await database.SiteBreaks.AsNoTracking().Where(item => item.Site == site.Alias)
            .OrderBy(item => item.StartedAt).ToListAsync(cancellationToken);
        var last = await database.SiteChecks.AsNoTracking().Where(check => check.Site == site.Alias)
            .OrderByDescending(check => check.At).Select(check => (long?)check.At).FirstOrDefaultAsync(cancellationToken);
        var byDay = days.ToDictionary(day => day.Day);
        return new SiteDetail
        {
            SchemaVersion = 1,
            GeneratedAt = now,
            Alias = site.Alias,
            Containers = site.Containers.Select(container => View(container, now)).ToArray(),
            Days = Enumerable.Range(today - ListedDays + 1, ListedDays).Select(day => new SiteDayView(
                DateOnly.FromDateTime(DateTime.UnixEpoch.AddDays(day)),
                byDay.GetValueOrDefault(day)?.Checks ?? 0, byDay.GetValueOrDefault(day)?.Answered ?? 0)).ToArray(),
            Outages = breaks.Where(item => item.IsOutage).Reverse().Take(ListedOutages).Select(item => new SiteOutage(
                SiteTime.At(item.StartedAt), item.EndAsOf(now.ToUnixTimeSeconds()) is { } end ? SiteTime.At(end) : null,
                SitesProjection.CauseOf(item.Cause))).ToArray(),
            Records = new SiteRecords(
                days.Count > 0 ? SiteTime.At(days[0].FirstAt) : null,
                Record(days.Where(day => day.FastestAt is not null).MinBy(day => day.FastestMicroseconds), day => (day.FastestMicroseconds, day.FastestAt)),
                Record(days.Where(day => day.SlowestAt is not null).MaxBy(day => day.SlowestMicroseconds), day => (day.SlowestMicroseconds, day.SlowestAt)),
                days.Count > 0 && last is { } newest ? LongestRun(days[0].FirstAt, breaks, newest, now) : null),
            Visits = site.IsCounted ? await VisitsAsync(site.Alias, now, cancellationToken) : null,
        };
    }

    private async Task<SiteVisitsDetail> VisitsAsync(string alias, DateTimeOffset now, CancellationToken cancellationToken)
    {
        var second = now.ToUnixTimeSeconds();
        var today = SiteDay.Of(second);
        var countries = database.SiteVisitCountries.AsNoTracking().Where(item => item.Site == alias && item.Day <= today);
        var week = await countries.Where(item => item.Day > today - CountryDays).ToListAsync(cancellationToken);
        var seen = await countries.GroupBy(item => item.Country)
            .Select(group => new { Country = group.Key, Day = group.Max(item => item.Day) })
            .ToListAsync(cancellationToken);

        // The last hour is the one that is still going on. An hour in which the edge's count never came is not one
        // in which nobody came.
        var hoursFrom = (second / HourSeconds - (ListedHours - 1)) * HourSeconds;
        var hours = new int?[ListedHours];
        var marked = await database.SiteCountedMinutes.AsNoTracking()
            .Where(item => item.Minute >= hoursFrom && item.Minute <= second)
            .Select(item => (item.Minute - hoursFrom) / HourSeconds).Distinct()
            .ToListAsync(cancellationToken);
        foreach (var hour in marked)
        {
            hours[hour] = 0;
        }

        var minutes = database.SiteTraffic.AsNoTracking()
            .Where(item => item.Site == alias && item.Minute >= hoursFrom && item.Minute <= second)
            .Select(item => new { item.Minute, item.People });
        await foreach (var minute in minutes.AsAsyncEnumerable().WithCancellation(cancellationToken))
        {
            var hour = (minute.Minute - hoursFrom) / HourSeconds;
            hours[hour] = (hours[hour] ?? 0) + minute.People;
        }

        var busiest = await database.SiteTrafficDays.AsNoTracking()
            .Where(day => day.Site == alias && day.Day <= today && day.BusiestRequests > 0)
            .OrderByDescending(day => day.BusiestRequests).ThenBy(day => day.Day)
            .Select(day => new { day.BusiestRequests, day.BusiestMinute })
            .FirstOrDefaultAsync(cancellationToken);
        // The edge counts all the sites at once: since it began, a site nobody asked for is one with no visits.
        var firstMinute = await database.SiteCountedMinutes.MinAsync(item => (long?)item.Minute, cancellationToken);
        var firstDay = await database.SiteTrafficDays.MinAsync(day => (int?)day.Day, cancellationToken);
        var since = new[] { firstMinute is { } minuteAt ? SiteDay.Of(minuteAt) : null, firstDay }.Min();
        return new SiteVisitsDetail(
            since is { } day ? Date(day) : null,
            week.GroupBy(item => item.Country, StringComparer.Ordinal)
                .Select(group => new SiteCountryCount(group.Key, group.Sum(item => item.People)))
                .OrderByDescending(item => item.People).ThenBy(item => item.Country, StringComparer.Ordinal)
                .ToArray(),
            SiteTime.At(hoursFrom),
            hours,
            busiest is null ? null : new SiteBusiest(busiest.BusiestRequests, SiteTime.At(busiest.BusiestMinute)),
            seen.OrderBy(item => item.Country, StringComparer.Ordinal)
                .Select(item => new SiteCountrySeen(item.Country, Date(item.Day))).ToArray(),
            catalog.Home);
    }

    private static DateOnly Date(int day) => DateOnly.FromDayNumber(Epoch + day);

    public async Task<SiteHistory> ReadAsync(ApprovedSite site, SiteWindow window, CancellationToken cancellationToken)
    {
        var now = clock.GetUtcNow();
        var second = now.ToUnixTimeSeconds();
        // The last part is the one that is still going on.
        var first = second / window.BucketSeconds * window.BucketSeconds - (window.Buckets - 1L) * window.BucketSeconds;
        var taken = Enumerable.Range(0, window.Buckets).Select(_ => new List<int>()).ToArray();
        var failed = new int[window.Buckets];
        var checks = database.SiteChecks.AsNoTracking()
            .Where(check => check.Site == site.Alias && check.At >= first && check.At <= second)
            .Select(check => new { check.At, check.Microseconds });
        await foreach (var check in checks.AsAsyncEnumerable().WithCancellation(cancellationToken))
        {
            var bucket = (int)((check.At - first) / window.BucketSeconds);
            if (check.Microseconds is { } microseconds)
            {
                taken[bucket].Add(microseconds);
            }
            else
            {
                failed[bucket]++;
            }
        }

        var requests = site.IsCounted ? await RequestsAsync(site.Alias, window, first, second, cancellationToken) : null;
        return new SiteHistory
        {
            SchemaVersion = 1,
            GeneratedAt = now,
            Alias = site.Alias,
            Window = window.Name,
            BucketSeconds = window.BucketSeconds,
            Edges = Edges,
            Buckets = taken.Select((answers, index) =>
                Bucket(SiteTime.At(first + (long)index * window.BucketSeconds), answers, failed[index]) with
                {
                    Requests = requests?[index],
                }).ToArray(),
        };
    }

    // What visitors asked for in each part, by how it was answered; nothing of a part in which the edge's count never
    // came.
    private async Task<SiteRequestCounts?[]> RequestsAsync(
        string alias, SiteWindow window, long first, long second, CancellationToken cancellationToken)
    {
        var counted = new bool[window.Buckets];
        var marked = await database.SiteCountedMinutes.AsNoTracking()
            .Where(item => item.Minute >= first && item.Minute <= second)
            .Select(item => (item.Minute - first) / window.BucketSeconds).Distinct()
            .ToListAsync(cancellationToken);
        foreach (var bucket in marked)
        {
            counted[bucket] = true;
        }

        var sums = new int[window.Buckets, 4];
        var minutes = database.SiteTraffic.AsNoTracking()
            .Where(item => item.Site == alias && item.Minute >= first && item.Minute <= second)
            .Select(item => new { item.Minute, item.Answered, item.Moved, item.Missing, item.Failed });
        await foreach (var minute in minutes.AsAsyncEnumerable().WithCancellation(cancellationToken))
        {
            var bucket = (int)((minute.Minute - first) / window.BucketSeconds);
            counted[bucket] = true;
            sums[bucket, 0] += minute.Answered;
            sums[bucket, 1] += minute.Moved;
            sums[bucket, 2] += minute.Missing;
            sums[bucket, 3] += minute.Failed;
        }

        return Enumerable.Range(0, window.Buckets)
            .Select(bucket => counted[bucket]
                ? new SiteRequestCounts(sums[bucket, 0], sums[bucket, 1], sums[bucket, 2], sums[bucket, 3]) : null)
            .ToArray();
    }

    private static SiteBucket Bucket(DateTimeOffset startedAt, List<int> answers, int failed)
    {
        answers.Sort();
        var steps = new int[Edges.Length + 1];
        foreach (var microseconds in answers)
        {
            // A border belongs to the step above it.
            var step = Array.FindIndex(Edges, edge => microseconds < edge * 1000);
            steps[step < 0 ? Edges.Length : step]++;
        }

        return new SiteBucket
        {
            StartedAt = startedAt,
            Checks = answers.Count + failed,
            Failed = failed,
            Steps = steps,
            Median = Percentile(answers, 0.5),
            P90 = Percentile(answers, 0.9),
        };
    }

    // The smallest answer that at least this part of them did not exceed: always one that was measured.
    private static double? Percentile(List<int> sorted, double part) =>
        sorted.Count == 0 ? null : SiteTime.Milliseconds(sorted[(int)Math.Ceiling(part * sorted.Count) - 1]);

    private static SiteRecord? Record(SiteDay? day, Func<SiteDay, (int? Microseconds, long? At)> read) =>
        day is not null && read(day) is ({ } microseconds, { } at)
            ? new SiteRecord(microseconds / 1000.0, SiteTime.At(at)) : null;

    // Between two breaks the site answered every time but, at most, one at a time. The last run is still going on
    // if somebody checked just now.
    private static SiteRun? LongestRun(long since, List<SiteBreak> breaks, long newest, DateTimeOffset now)
    {
        var start = since;
        (long Start, long End) longest = (since, since);
        foreach (var item in breaks)
        {
            longest = Longer(longest, (start, item.StartedAt));
            start = item.EndedAt ?? long.MaxValue;
        }

        var last = (start, newest);
        var isLast = start < newest && Longer(longest, last) == last;
        longest = isLast ? last : longest;
        var isGoingOn = isLast && now - SiteTime.At(newest) < HostTelemetry.Freshness;
        return longest.End > longest.Start
            ? new SiteRun(SiteTime.At(longest.Start), isGoingOn ? null : SiteTime.At(longest.End)) : null;
    }

    private static (long Start, long End) Longer((long Start, long End) known, (long Start, long End) next) =>
        next.End - next.Start > known.End - known.Start ? next : known;

    private SiteContainerView View(SiteContainerSource container, DateTimeOffset now)
    {
        var series = readings.Container(container);
        if (series is null || now - series.Latest.At >= HostTelemetry.Freshness)
        {
            return new SiteContainerView { Name = container.Name, State = "unknown", CpuLine = [] };
        }

        var latest = series.Latest;
        return new SiteContainerView
        {
            Name = container.Name,
            Version = latest.Version,
            State = latest.State,
            StartedAt = latest.StartedAt,
            Restarts = latest.Restarts,
            MemoryUsedBytes = latest.MemoryUsedBytes,
            MemoryLimitBytes = latest.MemoryLimitBytes,
            CpuCores = latest.CpuCores,
            CpuLimitCores = latest.CpuLimitCores,
            CpuLine = series.Cpu.Select(point => point.Cores).ToArray(),
        };
    }
}
