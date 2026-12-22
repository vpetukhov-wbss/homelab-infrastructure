using HomeLab.Pulse.Api.Telemetry.Persistence;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// FreshUntil is when it has to be made again although no check has come. CountedAt is when the edge's count of the
// visits last came, while it is believed.
internal sealed record SitesProjectionResult(IReadOnlyList<SiteView> Sites, DateTimeOffset FreshUntil, DateTimeOffset? CountedAt = null);

// The list of the sites as the owner sees it.
internal sealed class SitesProjection(SiteCatalog catalog, SiteReadings readings, TelemetryDbContext database)
{
    private const int ListedDays = 30;
    private const long HourSeconds = 3600;
    private const long DaySeconds = 24 * HourSeconds;
    // As many as a lane can tell apart; more are thinned out evenly.
    private const int ListedRequests = 150;
    private static readonly TimeSpan RecentRequests = TimeSpan.FromMinutes(5);
    private static readonly TimeSpan Freshness = HostTelemetry.Freshness;
    // The last hour and the days move on by themselves, and the containers' readings age.
    private static readonly TimeSpan LongestHold = TimeSpan.FromMinutes(1);

    public async Task<SitesProjectionResult> ReadAsync(DateTimeOffset now, CancellationToken cancellationToken)
    {
        // The edge's count is believed while it keeps coming: a count that stopped would read as nobody coming.
        var countedAt = readings.CountedAt is { } counted && now - counted < Freshness ? counted : (DateTimeOffset?)null;
        var views = new List<SiteView>(catalog.Sites.Count);
        foreach (var site in catalog.Sites)
        {
            views.Add(await ViewAsync(site, now, countedAt is not null, cancellationToken));
        }

        // The checks come together and grow old together, and so do the counts of all the sites. Nothing of a single
        // site is waited for here: when the list is sent again is seen by strangers too, and must not tell of a site
        // that they do not see.
        var latest = now + LongestHold;
        var freshUntil = new[] { views.Max(view => view.LastCheck?.At) + Freshness, countedAt + Freshness }
            .Where(until => until > now && until < latest).Min() ?? latest;
        return new SitesProjectionResult(views, freshUntil, countedAt);
    }

    private async Task<SiteView> ViewAsync(ApprovedSite site, DateTimeOffset now, bool isCounting, CancellationToken cancellationToken)
    {
        var second = now.ToUnixTimeSeconds();
        var ofSite = database.SiteChecks.AsNoTracking().Where(check => check.Site == site.Alias && check.At <= second);
        var hour = await ofSite.Where(check => check.At > second - HourSeconds).OrderBy(check => check.At).ToListAsync(cancellationToken);
        var last = hour.Count > 0 ? hour[^1]
            : await ofSite.OrderByDescending(check => check.At).FirstOrDefaultAsync(cancellationToken);
        var days = database.SiteDays.AsNoTracking().Where(day => day.Site == site.Alias);
        var firstDay = SiteDay.Of(second) - ListedDays + 1;
        var listed = await days.Where(day => day.Day >= firstDay && day.Day < firstDay + ListedDays).ToDictionaryAsync(day => day.Day, cancellationToken);
        var countingSince = await days.OrderBy(day => day.Day).Select(day => (long?)day.FirstAt).FirstOrDefaultAsync(cancellationToken);
        var newestBreak = await database.SiteBreaks.AsNoTracking()
            .Where(item => item.Site == site.Alias && item.StartedAt <= second)
            .OrderByDescending(item => item.StartedAt).FirstOrDefaultAsync(cancellationToken);

        var runSince = newestBreak is null ? countingSince : newestBreak.EndedAt;
        var outage = Outage(last, newestBreak, runSince);
        var state = last is null || now - SiteTime.At(last.At) >= Freshness ? "unknown" : outage is null ? "up" : "down";
        var containers = site.Containers.Select(container => (Container: container, Reading: Current(container, now))).ToArray();
        var main = Array.Find(containers, item => item.Container.IsMain).Reading;
        return new SiteView
        {
            Alias = site.Alias,
            Name = site.Name,
            About = site.About,
            Icon = site.Icon,
            Access = site.IsPublic ? "public" : "private",
            Detail = site.IsStatusOnly ? "status" : "full",
            Url = site.Url?.AbsoluteUri,
            Node = site.Node,
            State = state,
            Since = state switch
            {
                "up" => runSince is { } start ? SiteTime.At(start) : null,
                "down" => SiteTime.At(outage!.StartedAt),
                _ => null,
            },
            // What stands in the way now. The list of outages says what broke first: the edge may be back, and the app not.
            Cause = state == "down" ? CauseOf(last!.Failure) : null,
            LastCheck = last is null ? null : LastCheck(last, readings.Check(site.Alias)),
            Recent = Recent(hour),
            LastHour = new SiteHour(hour.Count, hour.Count(check => !check.Failed)),
            Uptime = new SiteUptime(listed.Count, listed.Values.Sum(day => day.Checks), listed.Values.Sum(day => day.Answered)),
            Days = Enumerable.Range(firstDay, ListedDays)
                .Select(day => listed.TryGetValue(day, out var counted) ? 100.0 * counted.Answered / counted.Checks : (double?)null)
                .ToArray(),
            CertificateExpiresAt = readings.CertificateExpiresAt(site.Alias),
            Memory = Memory(containers.Select(item => item.Reading).ToArray()),
            RunningSince = main is { State: "running" } ? main.StartedAt : null,
            Version = main?.Version is { } version ? new SiteVersion(version, main.CreatedAt) : null,
            Traffic = site.IsCounted && isCounting ? await TrafficAsync(site.Alias, now, cancellationToken) : null,
        };
    }

    private async Task<SiteTrafficView> TrafficAsync(string alias, DateTimeOffset now, CancellationToken cancellationToken)
    {
        var second = now.ToUnixTimeSeconds();
        var day = await database.SiteTraffic.AsNoTracking()
            .Where(item => item.Site == alias && item.Minute > second - DaySeconds && item.Minute <= second)
            .ToListAsync(cancellationToken);
        var hour = day.Where(item => item.Minute > second - HourSeconds).ToArray();
        var recent = readings.Requests(alias, now - RecentRequests);
        return new SiteTrafficView(
            new SiteRequestCounts(hour.Sum(item => item.Answered), hour.Sum(item => item.Moved),
                hour.Sum(item => item.Missing), hour.Sum(item => item.Failed)),
            new SiteVisitCounts(day.Sum(item => item.People), day.Sum(item => item.Bots), day.Sum(item => item.Own)),
            recent.Count <= ListedRequests ? recent
                : Enumerable.Range(0, ListedRequests).Select(index => recent[index * recent.Count / ListedRequests]).ToArray());
    }

    internal static string? CauseOf(SiteFailure failure) => failure switch
    {
        SiteFailure.Edge => "edge",
        SiteFailure.Path => "path",
        SiteFailure.App => "app",
        SiteFailure.Certificate => "certificate",
        _ => null,
    };

    // A reading from the last 90 seconds; an older one is not what is so now.
    private SiteContainerReading? Current(SiteContainerSource container, DateTimeOffset now) =>
        readings.Container(container)?.Latest is { } latest && now - latest.At < Freshness ? latest : null;

    // What the site is in now. One failed check among good ones is not an outage yet; but when it is the first
    // check of all, or the first after a silence, no good one says that the site works.
    private static SiteBreak? Outage(SiteCheck? last, SiteBreak? newestBreak, long? runSince) =>
        newestBreak is { IsOutage: true, EndedAt: null } ? newestBreak
        : last is { Failed: true } && last.At == runSince
            ? new SiteBreak { Site = last.Site, StartedAt = last.At, LastFailedAt = last.At, Cause = last.Failure }
        : null;

    // The database has the time of the newest check, the memory its parts, unless the receiver just started.
    private static SiteCheckView LastCheck(SiteCheck last, SiteCheckView? remembered)
    {
        var at = SiteTime.At(last.At);
        return remembered?.At == at ? remembered
            : new SiteCheckView(at, SiteTime.Milliseconds(last.Microseconds), null, SiteTime.Milliseconds(last.DirectMicroseconds));
    }

    private static SiteRecent? Recent(List<SiteCheck> hour)
    {
        if (hour.Count == 0)
        {
            return null;
        }

        var newest = hour[^1].At;
        var recent = hour.Where(check => newest - check.At < SiteReadings.LineLength.TotalSeconds).ToArray();
        return new SiteRecent(SiteTime.At(newest), recent.Select(check => newest - check.At).ToArray(),
            recent.Select(check => SiteTime.Milliseconds(check.Microseconds)).ToArray());
    }

    // A sum with a container missing would read as less than it is.
    private static SiteMemory? Memory(SiteContainerReading?[] containers) =>
        containers.Length > 0 && Array.TrueForAll(containers, reading => reading?.MemoryUsedBytes is not null)
            ? new SiteMemory(containers.Sum(reading => reading!.MemoryUsedBytes!.Value),
                Array.TrueForAll(containers, reading => reading!.MemoryLimitBytes is not null)
                    ? containers.Sum(reading => reading!.MemoryLimitBytes!.Value) : null)
            : null;
}
