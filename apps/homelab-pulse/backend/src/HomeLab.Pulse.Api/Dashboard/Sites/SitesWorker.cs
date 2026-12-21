using Microsoft.Data.Sqlite;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// Publishes the list when a check has come, and when nothing has come for so long that what is shown is no longer so.
internal sealed partial class SitesWorker(
    SiteReadings readings, IServiceScopeFactory scopes, SitesPublication publication, TimeProvider clock, ILogger<SitesWorker> logger)
    : BackgroundService
{
    internal static readonly TimeSpan Frequency = TimeSpan.FromSeconds(2);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        using var timer = new PeriodicTimer(Frequency, clock);
        long? published = null;
        var freshUntil = DateTimeOffset.MinValue;
        do
        {
            var now = clock.GetUtcNow();
            var revision = readings.Revision;
            if (published == revision && now < freshUntil)
            {
                continue;
            }

            try
            {
                await using var scope = scopes.CreateAsyncScope();
                var projection = await scope.ServiceProvider.GetRequiredService<SitesProjection>().ReadAsync(now, stoppingToken);
                publication.Publish(projection, now);
                (published, freshUntil) = (revision, projection.FreshUntil);
            }
            catch (SqliteException error)
            {
                LogPublicationFailure(logger, error.SqliteErrorCode);
            }
        }
        while (await timer.WaitForNextTickAsync(stoppingToken));
    }

    [LoggerMessage(Level = LogLevel.Warning, Message = "The sites could not be published (SQLite error code {ErrorCode}); will retry.")]
    private static partial void LogPublicationFailure(ILogger logger, int errorCode);
}
