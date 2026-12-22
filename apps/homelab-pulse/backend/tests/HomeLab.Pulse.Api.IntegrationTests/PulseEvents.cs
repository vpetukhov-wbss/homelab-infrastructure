using System.Text.Json;
using System.Threading.Channels;
using HomeLab.Pulse.Api.Dashboard.Realtime;
using Microsoft.AspNetCore.Http.Connections;
using Microsoft.AspNetCore.SignalR;
using Microsoft.AspNetCore.SignalR.Client;
using Xunit;

namespace HomeLab.Pulse.Api.IntegrationTests;

internal sealed class PulseEvents : IAsyncDisposable
{
    private readonly HubConnection _connection;
    private readonly IDisposable _handler;
    private readonly IDisposable _pipelinesHandler;
    private readonly Channel<JsonElement> _updates = Channel.CreateUnbounded<JsonElement>();
    private readonly IDisposable _sitesHandler;
    private readonly IDisposable _securityHandler;
    private readonly Channel<JsonElement> _pipelines = Channel.CreateUnbounded<JsonElement>();
    private readonly Channel<JsonElement> _sites = Channel.CreateUnbounded<JsonElement>();
    private readonly Channel<JsonElement> _security = Channel.CreateUnbounded<JsonElement>();

    public PulseEvents(Uri baseAddress, IReadOnlyDictionary<string, string>? headers = null)
    {
        _connection = new HubConnectionBuilder()
            .WithUrl(new Uri(baseAddress, "/hubs/pulse"), HttpTransportType.WebSockets, options =>
            {
                foreach (var (name, value) in headers ?? new Dictionary<string, string>(StringComparer.Ordinal))
                {
                    options.Headers[name] = value;
                }
            })
            .Build();
        _sitesHandler = _connection.On<JsonElement>(nameof(IPulseClient.SitesUpdated), snapshot =>
        {
            _sites.Writer.TryWrite(snapshot);
        });
        _handler = _connection.On<JsonElement>(nameof(IPulseClient.TelemetryUpdated), snapshot =>
        {
            _updates.Writer.TryWrite(snapshot);
        });
        _pipelinesHandler = _connection.On<JsonElement>(nameof(IPulseClient.PipelinesUpdated), snapshot =>
        {
            _pipelines.Writer.TryWrite(snapshot);
        });
        _securityHandler = _connection.On<JsonElement>(nameof(IPulseClient.SecurityUpdated), snapshot =>
        {
            _security.Writer.TryWrite(snapshot);
        });
    }

    // A client counts itself connected before the server has put it among those it sends to, and what is sent in
    // between never reaches it. The server answers a call only after that, even a call that it does not know.
    public async Task ConnectAsync(CancellationToken cancellationToken)
    {
        await _connection.StartAsync(cancellationToken);
        await Assert.ThrowsAsync<HubException>(() => _connection.InvokeAsync("AreYouReady", cancellationToken));
    }

    public Task DisconnectAsync(CancellationToken cancellationToken) => _connection.StopAsync(cancellationToken);

    public async Task<JsonElement> ReadAfterAsync(long revision, CancellationToken cancellationToken)
    {
        while (true)
        {
            var snapshot = await _updates.Reader.ReadAsync(cancellationToken);
            if (snapshot.GetProperty("revision").GetInt64() > revision)
            {
                return snapshot;
            }
        }
    }

    // The first pushed pipelines snapshot that satisfies the condition.
    public async Task<JsonElement> ReadPipelinesAsync(Func<JsonElement, bool> condition, CancellationToken cancellationToken)
    {
        while (true)
        {
            var snapshot = await _pipelines.Reader.ReadAsync(cancellationToken);
            if (condition(snapshot))
            {
                return snapshot;
            }
        }
    }

    // The first pushed list of sites that satisfies the condition.
    public async Task<JsonElement> ReadSitesAsync(Func<JsonElement, bool> condition, CancellationToken cancellationToken)
    {
        while (true)
        {
            var snapshot = await _sites.Reader.ReadAsync(cancellationToken);
            if (condition(snapshot))
            {
                return snapshot;
            }
        }
    }

    // The first pushed security snapshot that satisfies the condition.
    public async Task<JsonElement> ReadSecurityAsync(Func<JsonElement, bool> condition, CancellationToken cancellationToken)
    {
        while (true)
        {
            var snapshot = await _security.Reader.ReadAsync(cancellationToken);
            if (condition(snapshot))
            {
                return snapshot;
            }
        }
    }

    public async ValueTask DisposeAsync()
    {
        _sitesHandler.Dispose();
        _handler.Dispose();
        _pipelinesHandler.Dispose();
        _securityHandler.Dispose();
        await _connection.DisposeAsync();
    }
}
