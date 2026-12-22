using System.Threading.Channels;
using HomeLab.Pulse.Api.Dashboard.Overview;
using HomeLab.Pulse.Api.Dashboard.Pipelines;
using HomeLab.Pulse.Api.Dashboard.Security;
using HomeLab.Pulse.Api.Dashboard.Sites;
using Microsoft.AspNetCore.SignalR;

namespace HomeLab.Pulse.Api.Dashboard.Realtime;

internal sealed partial class PulseBroadcastWorker(
    IHubContext<PulseHub, IPulseClient> hub, ILogger<PulseBroadcastWorker> logger) : BackgroundService
{
    // Each kind of update has a channel of its own that keeps only the newest: a slow client
    // never makes the receiver queue what it would be told again.
    private readonly Channel<OverviewSnapshot> _overviews = Newest<OverviewSnapshot>();
    private readonly Channel<PipelinesSnapshot> _pipelines = Newest<PipelinesSnapshot>();
    private readonly Channel<PublishedSites> _sites = Newest<PublishedSites>();
    private readonly Channel<SecuritySnapshot> _security = Newest<SecuritySnapshot>();

    public void Publish(OverviewSnapshot snapshot) => _overviews.Writer.TryWrite(snapshot);

    public void Publish(PipelinesSnapshot snapshot) => _pipelines.Writer.TryWrite(snapshot);

    public void Publish(PublishedSites sites) => _sites.Writer.TryWrite(sites);

    public void Publish(SecuritySnapshot snapshot) => _security.Writer.TryWrite(snapshot);

    protected override Task ExecuteAsync(CancellationToken stoppingToken) => Task.WhenAll(
        RelayAsync(_overviews.Reader, (snapshot, token) => hub.Clients.All.TelemetryUpdated(snapshot, token),
            (snapshot, failure) => LogBroadcastFailure(logger, snapshot.Revision, failure), stoppingToken),
        RelayAsync(_pipelines.Reader, (snapshot, token) => hub.Clients.All.PipelinesUpdated(snapshot, token),
            (_, failure) => LogPipelinesBroadcastFailure(logger, failure), stoppingToken),
        RelayAsync(_sites.Reader, (sites, token) => Task.WhenAll(
                hub.Clients.Group(PulseHub.OwnerGroup).SitesUpdated(sites.Full, token),
                hub.Clients.Group(PulseHub.PublicGroup).SitesUpdated(sites.Public, token)),
            (_, failure) => LogSitesBroadcastFailure(logger, failure), stoppingToken),
        RelayAsync(_security.Reader, (snapshot, token) => hub.Clients.All.SecurityUpdated(snapshot, token),
            (_, failure) => LogSecurityBroadcastFailure(logger, failure), stoppingToken));

    private static Channel<T> Newest<T>() => Channel.CreateBounded<T>(new BoundedChannelOptions(1)
    {
        FullMode = BoundedChannelFullMode.DropOldest,
        SingleReader = true,
        SingleWriter = true,
    });

    private static async Task RelayAsync<T>(
        ChannelReader<T> updates, Func<T, CancellationToken, Task> send, Action<T, string> logFailure, CancellationToken stoppingToken)
    {
        await foreach (var update in updates.ReadAllAsync(stoppingToken))
        {
            try
            {
                await send(update, stoppingToken);
            }
            catch (Exception error) when (error is not OperationCanceledException || !stoppingToken.IsCancellationRequested)
            {
                logFailure(update, error.GetType().Name);
            }
        }
    }

    [LoggerMessage(Level = LogLevel.Warning, Message = "Overview broadcast for revision {Revision} failed ({FailureType}).")]
    private static partial void LogBroadcastFailure(ILogger logger, long revision, string failureType);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Pipelines broadcast failed ({FailureType}).")]
    private static partial void LogPipelinesBroadcastFailure(ILogger logger, string failureType);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Sites broadcast failed ({FailureType}).")]
    private static partial void LogSitesBroadcastFailure(ILogger logger, string failureType);

    [LoggerMessage(Level = LogLevel.Warning, Message = "Security broadcast failed ({FailureType}).")]
    private static partial void LogSecurityBroadcastFailure(ILogger logger, string failureType);
}
