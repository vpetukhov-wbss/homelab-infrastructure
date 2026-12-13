using System.Net;
using System.Text;
using System.Text.Json;
using HomeLab.Pulse.Api.Visitors;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc.Testing;
using Microsoft.Data.Sqlite;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Options;
using Microsoft.Extensions.Time.Testing;
using Xunit;

namespace HomeLab.Pulse.Api.IntegrationTests;

public sealed class VisitorsTests : IDisposable
{
    private const string PeerHeader = "X-Test-Peer";
    private const string Nginx = "172.18.0.5";
    private const string Chrome = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
    private const string Googlebot = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)";
    private static readonly DateTimeOffset Now = new(2026, 12, 12, 12, 0, 0, TimeSpan.Zero);
    private readonly DirectoryInfo _temporary = Directory.CreateTempSubdirectory("pulse-visitors-tests-");
    private string DatabasePath => Path.Combine(_temporary.FullName, "pulse.db");

    [Fact]
    public async Task APublicVisitorIsCountedOnceAndOthersSeeOnlyTheNetwork()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock);
        var peered = Peered(app);
        using var client = peered.CreateClient();

        Assert.Equal(HttpStatusCode.NoContent, (await VisitAsync(client, "198.51.100.7")).StatusCode);
        clock.Advance(TimeSpan.FromMinutes(3));
        await VisitAsync(client, "198.51.100.7");

        using var response = await client.SendAsync(Get(forwardedFor: "203.0.113.9"));
        Assert.Equal(HttpStatusCode.OK, response.StatusCode);
        Assert.True(response.Headers.CacheControl?.NoStore);
        var root = JsonDocument.Parse(await response.Content.ReadAsStringAsync()).RootElement;
        Assert.Equal(1, root.GetProperty("schemaVersion").GetInt32());
        Assert.Equal(1, root.GetProperty("total").GetInt64());
        Assert.Equal(1, root.GetProperty("lastDay").GetInt32());
        Assert.Equal(Now, root.GetProperty("countingSince").GetDateTimeOffset());
        Assert.True(root.GetProperty("masked").GetBoolean());
        var visitor = Assert.Single(root.GetProperty("recent").EnumerateArray());
        Assert.Equal("198.51.x.x", visitor.GetProperty("address").GetString());
        Assert.Equal(Now.AddMinutes(3), visitor.GetProperty("lastSeen").GetDateTimeOffset());
        Assert.Equal("Chrome · Windows", visitor.GetProperty("client").GetString());
        Assert.False(visitor.GetProperty("bot").GetBoolean());
        Assert.Equal(2, visitor.GetProperty("visits").GetInt32());
        Assert.DoesNotContain("198.51.100.7", root.GetRawText(), StringComparison.Ordinal);
    }

    [Fact]
    public async Task TheOwnersNetworksSeeFullAddressesAndNobodySeesThemselves()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock);
        var peered = Peered(app);
        using var client = peered.CreateClient();
        await VisitAsync(client, "198.51.100.7");
        clock.Advance(TimeSpan.FromMinutes(1));
        await VisitAsync(client, "2001:db8:1234::1");

        // Over WireGuard, through the dashboard's nginx.
        var owner = await ReadAsync(client, Get(forwardedFor: "10.44.1.5"));
        Assert.False(owner.GetProperty("masked").GetBoolean());
        Assert.Equal(["2001:db8:1234::1", "198.51.100.7"], Addresses(owner));

        var visitor = await ReadAsync(client, Get(forwardedFor: "198.51.100.7"));
        Assert.Equal(["2001:db8:x:x::"], Addresses(visitor));
        Assert.Equal(2, visitor.GetProperty("total").GetInt64());
    }

    [Fact]
    public async Task TheOwnersNetworksAndTheHomeAreNeverRecorded()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now));
        var peered = Peered(app);
        using var client = peered.CreateClient();
        peered.Services.GetRequiredService<HomeAddress>().Replace([IPAddress.Parse("203.0.113.50")]);

        foreach (var address in new[] { "10.44.1.5", "192.168.0.35", "172.17.0.1", "127.0.0.1", "fd00::5", "203.0.113.50", "::ffff:203.0.113.50" })
        {
            Assert.Equal(HttpStatusCode.NoContent, (await VisitAsync(client, address)).StatusCode);
        }

        // Straight from the overlay, with nothing forwarded.
        using var direct = Visit(owner: false);
        direct.Headers.Add(PeerHeader, "10.44.0.1");
        Assert.Equal(HttpStatusCode.NoContent, (await client.SendAsync(direct)).StatusCode);

        var root = await ReadAsync(client, Get(forwardedFor: "10.44.1.5"));
        Assert.Equal(0, root.GetProperty("total").GetInt64());
        Assert.Empty(Addresses(root));
        Assert.Equal(JsonValueKind.Null, root.GetProperty("countingSince").ValueKind);
    }

    [Fact]
    public async Task AForwardedHeaderFromAPublicPeerIsIgnored()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now));
        var peered = Peered(app);
        using var client = peered.CreateClient();

        // A visitor who reached the receiver directly cannot pass for the owner's network.
        using var visit = Visit(owner: false);
        visit.Headers.Add(PeerHeader, "198.51.100.7");
        visit.Headers.Add("X-Forwarded-For", "10.44.1.5");
        await client.SendAsync(visit);
        using var read = new HttpRequestMessage(HttpMethod.Get, VisitorsEndpoint.VisitorsPath);
        read.Headers.Add(PeerHeader, "203.0.113.9");
        read.Headers.Add("X-Forwarded-For", "10.44.1.5");
        var root = await ReadAsync(client, read);

        Assert.True(root.GetProperty("masked").GetBoolean());
        Assert.Equal(["198.51.x.x"], Addresses(root));
    }

    [Fact]
    public async Task TheOwnersBrowserHidesItsAddressRetroactivelyForAWeek()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock);
        var peered = Peered(app);
        using var client = peered.CreateClient();
        await VisitAsync(client, "198.51.100.7");
        await VisitAsync(client, "198.51.100.8");

        await VisitAsync(client, "198.51.100.7", owner: true);
        var hidden = await ReadAsync(client, Get(forwardedFor: "10.44.1.5"));
        Assert.Equal(["198.51.100.8"], Addresses(hidden));
        Assert.Equal(1, hidden.GetProperty("total").GetInt64());

        // Another browser on the same address, within the week: still the owner's.
        clock.Advance(TimeSpan.FromDays(7) - TimeSpan.FromTicks(1));
        await VisitAsync(client, "198.51.100.7");
        Assert.Equal(1, (await ReadAsync(client, Get(forwardedFor: "10.44.1.5"))).GetProperty("total").GetInt64());

        clock.Advance(TimeSpan.FromTicks(1));
        await VisitAsync(client, "198.51.100.7");
        var expired = await ReadAsync(client, Get(forwardedFor: "10.44.1.5"));
        Assert.Equal(2, expired.GetProperty("total").GetInt64());
        Assert.Equal(["198.51.100.7", "198.51.100.8"], Addresses(expired));
    }

    [Fact]
    public async Task BotsAreListedButNotCountedUntilABrowserComesFromTheAddress()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock);
        var peered = Peered(app);
        using var client = peered.CreateClient();

        await VisitAsync(client, "66.249.74.77", userAgent: Googlebot);
        var bot = await ReadAsync(client, Get(forwardedFor: "10.44.1.5"));
        Assert.Equal(0, bot.GetProperty("total").GetInt64());
        Assert.Equal(0, bot.GetProperty("lastDay").GetInt32());
        var entry = Assert.Single(bot.GetProperty("recent").EnumerateArray());
        Assert.True(entry.GetProperty("bot").GetBoolean());
        Assert.Equal("Googlebot", entry.GetProperty("client").GetString());

        clock.Advance(TimeSpan.FromMinutes(1));
        await VisitAsync(client, "66.249.74.77");
        clock.Advance(TimeSpan.FromMinutes(1));
        await VisitAsync(client, "66.249.74.77", userAgent: Googlebot);
        var person = await ReadAsync(client, Get(forwardedFor: "10.44.1.5"));
        Assert.Equal(1, person.GetProperty("total").GetInt64());
        entry = Assert.Single(person.GetProperty("recent").EnumerateArray());
        Assert.False(entry.GetProperty("bot").GetBoolean());
        Assert.Equal("Chrome · Windows", entry.GetProperty("client").GetString());
        Assert.Equal(3, entry.GetProperty("visits").GetInt32());
    }

    [Fact]
    public async Task TheListHoldsTheLatestTwentyNewestFirstAndTheDayCountsOnlyTheLastDay()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock);
        var peered = Peered(app);
        using var client = peered.CreateClient();
        for (var host = 1; host <= 25; host++)
        {
            await VisitAsync(client, $"198.51.100.{host}");
            clock.Advance(TimeSpan.FromHours(1));
        }

        var root = await ReadAsync(client, Get(forwardedFor: "10.44.1.5"));
        Assert.Equal(25, root.GetProperty("total").GetInt64());
        // Visited at -25 h ... -1 h: the ones at -1 h to -23 h are within the last day.
        Assert.Equal(23, root.GetProperty("lastDay").GetInt32());
        Assert.Equal(Enumerable.Range(6, 20).Reverse().Select(host => $"198.51.100.{host}"), Addresses(root));
    }

    [Fact]
    public async Task TheWorkerDropsAddressesAwayForThirtyDaysAndExpiredMarksButKeepsTheTotal()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock);
        var peered = Peered(app);
        using var client = peered.CreateClient();
        await VisitAsync(client, "198.51.100.7");
        await VisitAsync(client, "198.51.100.8");
        await VisitAsync(client, "198.51.100.10");
        await VisitAsync(client, "198.51.100.9", owner: true);

        // As of the worker's next tick, five minutes on: .7 left one tick before the cutoff, .8 exactly at it.
        var cutoff = Now.AddMinutes(5).Add(-VisitorStore.Retention).UtcTicks;
        await using var connection = PulseApiFactory.Connect(DatabasePath);
        await connection.OpenAsync();
        await ExecuteAsync(connection, $"UPDATE Visitors SET LastSeenUtcTicks = {cutoff - 1} WHERE Address = '198.51.100.7'");
        await ExecuteAsync(connection, $"UPDATE Visitors SET LastSeenUtcTicks = {cutoff} WHERE Address = '198.51.100.8'");
        await ExecuteAsync(connection, $"UPDATE OwnerAddresses SET UntilUtcTicks = {Now.AddMinutes(5).UtcTicks}");

        clock.Advance(TimeSpan.FromMinutes(5));
        var deadline = DateTime.UtcNow.AddSeconds(10);
        string[] remaining;
        do
        {
            await Task.Delay(20);
            remaining = Addresses(await ReadAsync(client, Get(forwardedFor: "10.44.1.5")));
        }
        while ((remaining.Length > 2 || await ScalarAsync(connection, "SELECT COUNT(*) FROM OwnerAddresses") > 0)
            && DateTime.UtcNow < deadline);

        Assert.Equal(["198.51.100.10", "198.51.100.8"], remaining);
        Assert.Equal(0L, await ScalarAsync(connection, "SELECT COUNT(*) FROM OwnerAddresses"));
        Assert.Equal(3, (await ReadAsync(client, Get(forwardedFor: "10.44.1.5"))).GetProperty("total").GetInt64());
    }

    [Fact]
    public async Task SimultaneousFirstVisitsFromOneAddressCountOnce()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now));
        var peered = Peered(app);
        using var client = peered.CreateClient();

        await Task.WhenAll(Enumerable.Range(0, 10).Select(_ => VisitAsync(client, "198.51.100.7")));

        var root = await ReadAsync(client, Get(forwardedFor: "10.44.1.5"));
        Assert.Equal(1, root.GetProperty("total").GetInt64());
        Assert.Equal(10, Assert.Single(root.GetProperty("recent").EnumerateArray()).GetProperty("visits").GetInt32());
    }

    [Fact]
    public async Task ALockedDatabaseAnswers503AndTheNextVisitIsRecorded()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now));
        var peered = Peered(app);
        using var client = peered.CreateClient();
        await VisitAsync(client, "198.51.100.8");
        await using var blocker = PulseApiFactory.Connect(DatabasePath);
        await blocker.OpenAsync();

        using (var writeLock = blocker.BeginTransaction(deferred: false))
        {
            using var visit = Visit(owner: false);
            visit.Headers.Add(PeerHeader, Nginx);
            visit.Headers.Add("X-Forwarded-For", "198.51.100.7");
            using var refused = await client.SendAsync(visit);
            Assert.Equal(HttpStatusCode.ServiceUnavailable, refused.StatusCode);
            writeLock.Rollback();
        }

        await VisitAsync(client, "198.51.100.7");
        Assert.Equal(2, (await ReadAsync(client, Get(forwardedFor: "10.44.1.5"))).GetProperty("total").GetInt64());
    }

    [Fact]
    public async Task AnAddressThatTurnsOutToBeTheHomeIsForgottenWithItsShareOfTheTotal()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now));
        var peered = Peered(app);
        using var client = peered.CreateClient();
        await VisitAsync(client, "198.51.100.7");
        await VisitAsync(client, "198.51.100.8", userAgent: Googlebot);
        await VisitAsync(client, "198.51.100.9");

        await using (var scope = peered.Services.CreateAsyncScope())
        {
            var store = scope.ServiceProvider.GetRequiredService<VisitorStore>();
            Assert.Equal(2, await store.ForgetAsync(
                [IPAddress.Parse("198.51.100.7"), IPAddress.Parse("::ffff:198.51.100.8"), IPAddress.Parse("203.0.113.1")],
                CancellationToken.None));
            Assert.Equal(0, await store.ForgetAsync([], CancellationToken.None));
        }

        var root = await ReadAsync(client, Get(forwardedFor: "10.44.1.5"));
        Assert.Equal(["198.51.100.9"], Addresses(root));
        Assert.Equal(1, root.GetProperty("total").GetInt64());
    }

    [Fact]
    public async Task OnlyAProxyOnTheRangesNginxTrustsIsBelieved()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now));
        var peered = Peered(app);
        using var client = peered.CreateClient();

        // Carrier-grade NAT and link-local are the owner's (never recorded), but they forward for nobody.
        foreach (var peer in new[] { "100.64.0.1", "169.254.1.1" })
        {
            using var visit = Visit(owner: false);
            visit.Headers.Add(PeerHeader, peer);
            visit.Headers.Add("X-Forwarded-For", "198.51.100.7");
            Assert.Equal(HttpStatusCode.NoContent, (await client.SendAsync(visit)).StatusCode);
        }

        Assert.Empty(Addresses(await ReadAsync(client, Get(forwardedFor: "10.44.1.5"))));
    }

    [Fact]
    public async Task AMalformedReportIsRejectedAndRecordsNothing()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now));
        var peered = Peered(app);
        using var client = peered.CreateClient();
        foreach (var (body, type, expected) in new[]
        {
            ("not json", "application/json", HttpStatusCode.BadRequest),
            ("null", "application/json", HttpStatusCode.BadRequest),
            ("{\"owner\":\"yes\"}", "application/json", HttpStatusCode.BadRequest),
            ("{\"owner\":false}", "text/plain", HttpStatusCode.UnsupportedMediaType),
        })
        {
            using var request = new HttpRequestMessage(HttpMethod.Post, VisitorsEndpoint.VisitPath)
            {
                Content = new StringContent(body, Encoding.UTF8, type),
            };
            request.Headers.Add(PeerHeader, Nginx);
            request.Headers.Add("X-Forwarded-For", "198.51.100.7");
            using var response = await client.SendAsync(request);
            Assert.Equal(expected, response.StatusCode);
        }

        Assert.Empty(Addresses(await ReadAsync(client, Get(forwardedFor: "10.44.1.5"))));
    }

    [Fact]
    public async Task TheHomeNameIsResolvedAtStartupAndAnInvalidOneStopsIt()
    {
        var settings = new Dictionary<string, string?>(StringComparer.Ordinal) { ["Visitors:HomeName"] = "localhost" };
        await using (var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now), dashboard: settings))
        {
            var home = app.Services.GetRequiredService<HomeAddress>();
            var deadline = DateTime.UtcNow.AddSeconds(10);
            while (!home.Contains(IPAddress.Loopback) && !home.Contains(IPAddress.IPv6Loopback) && DateTime.UtcNow < deadline)
            {
                await Task.Delay(20);
            }

            Assert.True(home.Contains(IPAddress.Loopback) || home.Contains(IPAddress.IPv6Loopback));
        }

        settings["Visitors:HomeName"] = "not a name";
        await using var invalid = new PulseApiFactory(DatabasePath, dashboard: settings);
        Assert.Throws<OptionsValidationException>(() => invalid.CreateClient());
    }

    [Theory]
    [InlineData("198.51.100.7", "198.51.x.x")]
    [InlineData("::ffff:198.51.100.7", "198.51.x.x")]
    [InlineData("2001:db8:1234::1", "2001:db8:x:x::")]
    [InlineData("2a01:5a8:3:4::1%3", "2a01:5a8:x:x::")]
    public void MaskKeepsOnlyTheNetwork(string address, string expected) =>
        Assert.Equal(expected, VisitorAddress.Mask(IPAddress.Parse(address)));

    [Theory]
    [InlineData("10.44.1.5", true)]
    [InlineData("172.31.255.1", true)]
    [InlineData("172.32.0.1", false)]
    [InlineData("100.64.0.1", true)]
    [InlineData("100.128.0.1", false)]
    [InlineData("::ffff:192.168.0.35", true)]
    [InlineData("fe80::1", true)]
    [InlineData("::1", true)]
    [InlineData("2001:db8::1", false)]
    [InlineData("203.0.113.77", false)]
    public void OwnNetworksAreThePrivateOnes(string address, bool own) =>
        Assert.Equal(own, VisitorAddress.IsOwn(IPAddress.Parse(address)));

    [Theory]
    [InlineData(Chrome, "Chrome · Windows", false)]
    [InlineData("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.0.0", "Edge · Windows", false)]
    [InlineData("Mozilla/5.0 (iPhone; CPU iPhone OS 18_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Mobile/15E148 Safari/604.1", "Safari · iOS", false)]
    [InlineData("Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36", "Chrome · Android", false)]
    [InlineData("Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0", "Firefox · Linux", false)]
    [InlineData("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15", "Safari · macOS", false)]
    [InlineData(Googlebot, "Googlebot", true)]
    [InlineData("Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) HeadlessChrome/131.0.0.0 Safari/537.36", "Headless Chrome", true)]
    [InlineData("curl/8.5.0", "Bot", true)]
    [InlineData("", "Unknown client", true)]
    [InlineData("SomethingNew/1.0", "Browser", false)]
    public void TheClientIsSummarizedWithoutTheHeader(string userAgent, string label, bool bot)
    {
        var summary = ClientSummary.FromUserAgent(userAgent);
        Assert.Equal(label, summary.Label);
        Assert.Equal(bot, summary.IsBot);
        Assert.True(summary.Label.Length <= ClientSummary.MaxLabelLength);
    }

    public void Dispose() => _temporary.Delete(recursive: true);

    // The test server has no TCP peer; this stands in for the one Kestrel would see. The parent disposes it.
    private static WebApplicationFactory<Program> Peered(PulseApiFactory app) =>
        app.WithWebHostBuilder(builder => builder.ConfigureServices(services =>
            services.AddSingleton<IStartupFilter, TestPeer>()));

    private static HttpRequestMessage Visit(bool owner) => new(HttpMethod.Post, VisitorsEndpoint.VisitPath)
    {
        Content = new StringContent(owner ? "{\"owner\":true}" : "{\"owner\":false}", Encoding.UTF8, "application/json"),
    };

    // Through the dashboard's nginx, as a visitor at `forwardedFor`.
    private static async Task<HttpResponseMessage> VisitAsync(HttpClient client, string forwardedFor, bool owner = false, string userAgent = Chrome)
    {
        using var request = Visit(owner);
        request.Headers.Add(PeerHeader, Nginx);
        request.Headers.Add("X-Forwarded-For", forwardedFor);
        request.Headers.TryAddWithoutValidation("User-Agent", userAgent);
        var response = await client.SendAsync(request);
        Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);
        return response;
    }

    private static HttpRequestMessage Get(string forwardedFor)
    {
        var request = new HttpRequestMessage(HttpMethod.Get, VisitorsEndpoint.VisitorsPath);
        request.Headers.Add(PeerHeader, Nginx);
        request.Headers.Add("X-Forwarded-For", forwardedFor);
        return request;
    }

    private static async Task<JsonElement> ReadAsync(HttpClient client, HttpRequestMessage request)
    {
        using (request)
        {
            using var response = await client.SendAsync(request);
            Assert.Equal(HttpStatusCode.OK, response.StatusCode);
            return JsonDocument.Parse(await response.Content.ReadAsStringAsync()).RootElement.Clone();
        }
    }

    private static string[] Addresses(JsonElement root) =>
        [.. root.GetProperty("recent").EnumerateArray().Select(item => item.GetProperty("address").GetString()!)];

    private static async Task ExecuteAsync(SqliteConnection connection, string sql)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = sql;
        Assert.Equal(1, await command.ExecuteNonQueryAsync());
    }

    private static async Task<long> ScalarAsync(SqliteConnection connection, string sql)
    {
        await using var command = connection.CreateCommand();
        command.CommandText = sql;
        return (long)(await command.ExecuteScalarAsync())!;
    }

    private sealed class TestPeer : IStartupFilter
    {
        public Action<IApplicationBuilder> Configure(Action<IApplicationBuilder> next) => app =>
        {
            app.Use((context, following) =>
            {
                if (context.Request.Headers.TryGetValue(PeerHeader, out var peer))
                {
                    context.Connection.RemoteIpAddress = IPAddress.Parse(peer.ToString());
                }

                return following(context);
            });
            next(app);
        };
    }
}
