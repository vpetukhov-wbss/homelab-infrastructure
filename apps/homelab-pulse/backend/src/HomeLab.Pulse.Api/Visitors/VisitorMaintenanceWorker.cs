using System.Net;
using System.Net.Sockets;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.Options;

namespace HomeLab.Pulse.Api.Visitors;

// Every five minutes: the home's address again, its rows if any slipped in, and rows past their retention.
// Five constructor parameters, all distinct DI types: none can be swapped without a compile error.
internal sealed partial class VisitorMaintenanceWorker(
    IServiceScopeFactory scopes,
    HomeAddress home,
    IOptions<VisitorOptions> options,
    TimeProvider clock,
    ILogger<VisitorMaintenanceWorker> logger) : BackgroundService
{
    private static readonly TimeSpan Interval = TimeSpan.FromMinutes(5);
    // Until the home's address is known, a visit from it would count: look again sooner.
    private static readonly TimeSpan RetryInterval = TimeSpan.FromSeconds(30);
    private static readonly TimeSpan LookupLimit = TimeSpan.FromSeconds(10);

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // The timer exists from the start, so a tick that falls while the first round still runs is kept.
        using var timer = new PeriodicTimer(RetryInterval, clock);
        var resolved = false;
        var due = DateTimeOffset.MinValue;
        do
        {
            var now = clock.GetUtcNow();
            if (!resolved || now >= due)
            {
                resolved = await RefreshHomeAsync(stoppingToken);
                await MaintainAsync(stoppingToken);
                due = now + Interval;
            }
        }
        while (await timer.WaitForNextTickAsync(stoppingToken));
    }

    // False when the name could not be resolved; the last known address then stays in force.
    private async Task<bool> RefreshHomeAsync(CancellationToken stoppingToken)
    {
        if (string.IsNullOrEmpty(options.Value.HomeName))
        {
            return true;
        }

        try
        {
            // getaddrinfo cannot be cancelled on Linux; the wait for it can.
            var addresses = await Dns.GetHostAddressesAsync(options.Value.HomeName, stoppingToken)
                .WaitAsync(LookupLimit, clock, stoppingToken);
            home.Replace(addresses);
            return true;
        }
        catch (Exception exception) when (exception is SocketException or TimeoutException)
        {
            LogLookupFailed(logger, exception.GetType().Name);
            return false;
        }
    }

    private async Task MaintainAsync(CancellationToken stoppingToken)
    {
        try
        {
            await using var scope = scopes.CreateAsyncScope();
            var store = scope.ServiceProvider.GetRequiredService<VisitorStore>();
            // A visit from a new home address, made before this lookup learned it.
            await store.ForgetAsync(home.Current, stoppingToken);
            var removed = await store.PurgeAsync(stoppingToken);
            if (removed > 0)
            {
                LogPurged(logger, removed);
            }
        }
        catch (SqliteException exception)
        {
            LogPurgeFailed(logger, exception.SqliteErrorCode);
        }
    }

    [LoggerMessage(Level = LogLevel.Warning, Message = "The home address could not be resolved ({Error}); the last known one stays.")]
    private static partial void LogLookupFailed(ILogger logger, string error);

    [LoggerMessage(Level = LogLevel.Information, Message = "Visitor retention removed {Removed} rows.")]
    private static partial void LogPurged(ILogger logger, int removed);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Visitor maintenance failed. SQLite error code {ErrorCode}.")]
    private static partial void LogPurgeFailed(ILogger logger, int errorCode);
}
