using HomeLab.Pulse.Api.Telemetry.Persistence;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// Each check for 35 days, enough for the longest window; the days and the outages for 400.
internal sealed partial class SiteRetention(TelemetryDbContext database, TimeProvider clock, ILogger<SiteRetention> logger)
{
    private const int CheckDays = 35;
    private const int SummaryDays = 400;

    public async Task RunAsync(CancellationToken cancellationToken)
    {
        var now = clock.GetUtcNow();
        var checks = now.AddDays(-CheckDays).ToUnixTimeSeconds();
        var oldestDay = SiteDay.Of(now.AddDays(-SummaryDays).ToUnixTimeSeconds());
        try
        {
            foreach (var site in await database.SiteDays.Select(day => day.Site).Distinct().ToListAsync(cancellationToken))
            {
                // The newest stays however old: it says when the silence began, should the checks come back.
                var newest = await database.SiteChecks.Where(check => check.Site == site)
                    .MaxAsync(check => (long?)check.At, cancellationToken) ?? 0;
                var cutoff = Math.Min(checks, newest);
                await database.SiteChecks.Where(check => check.Site == site && check.At < cutoff).ExecuteDeleteAsync(cancellationToken);
            }

            // Whole days, of both: an outage of a day that is still counted would be missing from its longest run.
            await database.SiteDays.Where(day => day.Day < oldestDay).ExecuteDeleteAsync(cancellationToken);
            await database.SiteBreaks.Where(item => item.EndedAt < oldestDay * SiteDay.Seconds).ExecuteDeleteAsync(cancellationToken);
        }
        catch (SqliteException exception)
        {
            LogInterrupted(logger, exception.SqliteErrorCode);
        }
    }

    [LoggerMessage(Level = LogLevel.Warning, Message = "The retention of the sites' checks stopped. SQLite error code {ErrorCode}.")]
    private static partial void LogInterrupted(ILogger logger, int errorCode);
}
