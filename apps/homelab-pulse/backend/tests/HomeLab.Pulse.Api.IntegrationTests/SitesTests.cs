using System.Net;
using System.Text.Json;
using System.Text.Json.Nodes;
using HomeLab.Pulse.Api.Dashboard.Sites;
using HomeLab.Pulse.Api.Telemetry.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Time.Testing;
using Xunit;
using static HomeLab.Pulse.Api.IntegrationTests.SiteSamples;

namespace HomeLab.Pulse.Api.IntegrationTests;

public sealed class SitesTests : IDisposable
{
    private const string PathToSites = "/api/v1/sites.json";
    private static readonly DateTimeOffset Now = new(2026, 12, 21, 12, 0, 0, TimeSpan.Zero);
    private static readonly TimeSpan Look = TimeSpan.FromSeconds(2);
    private readonly DirectoryInfo _temporary = Directory.CreateTempSubdirectory("pulse-sites-tests-");
    private string DatabasePath => Path.Combine(_temporary.FullName, "pulse.db");

    [Fact]
    public async Task TheOwnerSeesEverySiteWithEverythingThatIsKnown()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await ReportAsync(client);
        clock.Advance(Look);

        var snapshot = await WaitAsync(client, Owner, root => State(root, "shop") == "up");
        Assert.True(snapshot.GetProperty("owner").GetBoolean());
        Assert.Equal(15, snapshot.GetProperty("everySeconds").GetInt32());
        // In the order of the catalog.
        Assert.Equal(["shop", "firm", "safe"], Aliases(snapshot));
        var shop = Site(snapshot, "shop");
        Assert.Equal("Open shop", shop.GetProperty("name").GetString());
        Assert.Equal("https://shop.example.test/", shop.GetProperty("url").GetString());
        Assert.Equal("controller", shop.GetProperty("node").GetString());
        Assert.Equal(Now, shop.GetProperty("since").GetDateTimeOffset());
        var check = shop.GetProperty("lastCheck");
        Assert.Equal(Now, check.GetProperty("at").GetDateTimeOffset());
        Assert.Equal(20, check.GetProperty("milliseconds").GetDouble());
        Assert.Equal(4, check.GetProperty("directMilliseconds").GetDouble());
        Assert.Equal("""{"connect":0.5,"encrypt":8,"wait":10,"download":1.5,"lookup":2.5}""", check.GetProperty("parts").GetRawText());
        Assert.Equal("""{"checks":1,"answered":1}""", shop.GetProperty("lastHour").GetRawText());
        Assert.Equal("""{"days":1,"checks":1,"answered":1}""", shop.GetProperty("uptime").GetRawText());
        // Days before the first check are not good days: nobody looked.
        var days = shop.GetProperty("days").EnumerateArray().ToArray();
        Assert.Equal(30, days.Length);
        Assert.Equal(100, days[^1].GetDouble());
        Assert.All(days[..^1], day => Assert.Equal(JsonValueKind.Null, day.ValueKind));
        Assert.Equal(new DateTimeOffset(2027, 2, 1, 0, 0, 0, TimeSpan.Zero), shop.GetProperty("certificateExpiresAt").GetDateTimeOffset());
        Assert.Equal("""{"usedBytes":3000,"limitBytes":10000}""", shop.GetProperty("memory").GetRawText());
        Assert.Equal("abcdef1", shop.GetProperty("version").GetProperty("name").GetString());
        Assert.Equal(new DateTimeOffset(2026, 12, 20, 9, 0, 0, TimeSpan.Zero), shop.GetProperty("version").GetProperty("installedAt").GetDateTimeOffset());
        Assert.Equal(new DateTimeOffset(2026, 12, 20, 10, 0, 0, TimeSpan.Zero), shop.GetProperty("runningSince").GetDateTimeOffset());

        var safe = Site(snapshot, "safe");
        Assert.Equal("private", safe.GetProperty("access").GetString());
        Assert.Equal("1.21.4", safe.GetProperty("version").GetProperty("name").GetString());

        var (_, detail) = await GetAsync(client, "/api/v1/sites/shop.json", Owner);
        var containers = detail.GetProperty("containers").EnumerateArray().ToArray();
        Assert.Equal(["Web", "Database"], containers.Select(item => item.GetProperty("name").GetString()));
        Assert.Equal("17.2", containers[1].GetProperty("version").GetString());
        Assert.Equal("[0.25]", containers[0].GetProperty("cpuLine").GetRawText());
        Assert.Equal(90, detail.GetProperty("days").GetArrayLength());
        Assert.Equal("""{"day":"2026-12-21","checks":1,"answered":1}""", detail.GetProperty("days")[89].GetRawText());
    }

    [Fact]
    public async Task AStrangerIsNotToldThatAPrivateSiteExistsNorAnythingOfTheFirmButHowItAnswers()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await ReportAsync(client);
        clock.Advance(Look);

        var snapshot = await WaitAsync(client, Stranger, root => State(root, "shop") == "up");
        Assert.False(snapshot.GetProperty("owner").GetBoolean());
        Assert.Equal(["shop", "firm"], Aliases(snapshot));
        var firm = Site(snapshot, "firm");
        foreach (var name in new[] { "url", "node", "cause", "memory", "runningSince", "version" })
        {
            Assert.Equal(JsonValueKind.Null, firm.GetProperty(name).ValueKind);
        }

        Assert.Equal(JsonValueKind.Null, firm.GetProperty("lastCheck").GetProperty("directMilliseconds").ValueKind);
        Assert.Equal(20, firm.GetProperty("lastCheck").GetProperty("milliseconds").GetDouble());
        Assert.Equal("up", firm.GetProperty("state").GetString());
        // Our own commit, of a site that is open to all.
        Assert.Equal("abcdef1", Site(snapshot, "shop").GetProperty("version").GetProperty("name").GetString());

        var (_, firmDetail) = await GetAsync(client, "/api/v1/sites/firm.json", Stranger);
        Assert.Equal(JsonValueKind.Null, firmDetail.GetProperty("containers").ValueKind);
        var (_, shopDetail) = await GetAsync(client, "/api/v1/sites/shop.json", Stranger);
        // Which release of someone else's program runs is for the owner only.
        Assert.Equal(["abcdef1", null], shopDetail.GetProperty("containers").EnumerateArray().Select(item => item.GetProperty("version").GetString()));

        foreach (var path in new[] { "safe.json", "safe/1h.json", "safe/2h.json" })
        {
            var hidden = await GetAsync(client, $"/api/v1/sites/{path}", Stranger);
            var missing = await GetAsync(client, $"/api/v1/sites/{path.Replace("safe", "nothing", StringComparison.Ordinal)}", Stranger);
            Assert.Equal(HttpStatusCode.NotFound, hidden.Status);
            Assert.Equal(Without(missing.Body, "traceId"), Without(hidden.Body, "traceId"));
        }

        foreach (var answer in new[] { snapshot, firmDetail, shopDetail })
        {
            foreach (var secret in new[] { "safe", "Secret", "Keeper", "1.21.4", "17.2", "k-", "demo-", "firm.example", "Firm web" })
            {
                Assert.DoesNotContain(secret, answer.GetRawText(), StringComparison.Ordinal);
            }
        }

        // The answer that was made for the owner is not what a stranger is given a moment later.
        var (_, full) = await GetAsync(client, "/api/v1/sites/firm.json", Owner);
        Assert.Equal(1, full.GetProperty("containers").GetArrayLength());
        var (_, again) = await GetAsync(client, "/api/v1/sites/firm.json", Stranger);
        Assert.Equal(JsonValueKind.Null, again.GetProperty("containers").ValueKind);
    }

    // The owner may show a private site to everybody, as what it is: private, and with its status alone.
    private static Dictionary<string, string?> CatalogWithTheSafeListed()
    {
        var catalog = Catalog();
        // The receiver's JSON file gives a boolean as "True".
        catalog["Dashboard:Sites:2:Listed"] = "True";
        catalog["Dashboard:Sites:2:Detail"] = "status";
        return catalog;
    }

    [Fact]
    public async Task AStrangerIsToldOfAListedPrivateSiteAsPrivateAndOfItsStatusAlone()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: CatalogWithTheSafeListed());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await ReportAsync(client);
        clock.Advance(Look);

        var snapshot = await WaitAsync(client, Stranger, root => State(root, "shop") == "up");
        Assert.Equal(["shop", "firm", "safe"], Aliases(snapshot));
        var safe = Site(snapshot, "safe");
        // Listed is not open: the answer says private, so that a page can say so.
        Assert.Equal("private", safe.GetProperty("access").GetString());
        Assert.Equal("status", safe.GetProperty("detail").GetString());
        Assert.Equal("Secret keeper", safe.GetProperty("name").GetString());
        Assert.Equal("up", safe.GetProperty("state").GetString());
        foreach (var name in new[] { "url", "node", "cause", "memory", "runningSince", "version", "traffic" })
        {
            Assert.Equal(JsonValueKind.Null, safe.GetProperty(name).ValueKind);
        }

        Assert.Equal(JsonValueKind.Null, safe.GetProperty("lastCheck").GetProperty("directMilliseconds").ValueKind);
        var (status, detail) = await GetAsync(client, "/api/v1/sites/safe.json", Stranger);
        Assert.Equal(HttpStatusCode.OK, status);
        Assert.Equal(JsonValueKind.Null, detail.GetProperty("containers").ValueKind);
        Assert.Equal(JsonValueKind.Null, detail.GetProperty("visits").ValueKind);
        var (historyStatus, history) = await GetAsync(client, "/api/v1/sites/safe/1h.json", Stranger);
        Assert.Equal(HttpStatusCode.OK, historyStatus);
        Assert.All(history.GetProperty("buckets").EnumerateArray(), bucket => Assert.Equal(JsonValueKind.Null, bucket.GetProperty("requests").ValueKind));
        foreach (var answer in new[] { snapshot, detail, history })
        {
            foreach (var secret in new[] { "safe.example", "Keeper", "1.21.4", "k-", "demo-" })
            {
                Assert.DoesNotContain(secret, answer.GetRawText(), StringComparison.Ordinal);
            }
        }

        // The owner still has all of it.
        var full = Site(await WaitAsync(client, Owner, root => State(root, "safe") == "up"), "safe");
        Assert.Equal("https://safe.example.test/", full.GetProperty("url").GetString());
        Assert.Equal("1.21.4", full.GetProperty("version").GetProperty("name").GetString());
    }

    [Fact]
    public async Task TheLiveConnectionTellsAStrangerOfAListedPrivateSiteAsItTellsThemOfAPublicOne()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: CatalogWithTheSafeListed());
        app.UseKestrel(0);
        using var client = app.CreateClient();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        await using var stranger = Listen(client, Stranger);
        await stranger.ConnectAsync(deadline.Token);

        await ReportAsync(client);
        clock.Advance(Look);
        var told = await stranger.ReadSitesAsync(root => State(root, "shop") == "up", deadline.Token);
        Assert.Equal(["shop", "firm", "safe"], Aliases(told));
        Assert.False(told.GetProperty("owner").GetBoolean());
        var safe = Site(told, "safe");
        Assert.Equal("private", safe.GetProperty("access").GetString());
        Assert.Equal(JsonValueKind.Null, safe.GetProperty("memory").ValueKind);
        foreach (var secret in new[] { "safe.example", "Keeper", "1.21.4", "k-" })
        {
            Assert.DoesNotContain(secret, told.GetRawText(), StringComparison.Ordinal);
        }
    }

    [Theory]
    [InlineData("10.44.1.5", "10.44.0.4", null, true)]
    [InlineData("10.44.0.2", "10.44.0.4", "http://10.44.0.4:8088", true)]
    [InlineData("::ffff:10.44.1.5", "10.44.0.4", null, true)]
    // The dashboard's own public name, should it ever be asked for over WireGuard.
    [InlineData("10.44.1.5", "shop.example.test", "https://shop.example.test", true)]
    // The owner's own name for the dashboard, from WireGuard only.
    [InlineData("10.44.1.5", "mine.example.test", "https://mine.example.test", true)]
    [InlineData("10.44.1.5", "MINE.example.test", null, true)]
    [InlineData("198.51.100.7", "mine.example.test", "https://mine.example.test", false)]
    [InlineData("192.168.0.35", "mine.example.test", null, false)]
    // The home's LAN, Docker, the machine itself, the Internet, and the next network over.
    [InlineData("192.168.0.35", "10.44.0.4", null, false)]
    [InlineData("172.18.0.1", "10.44.0.4", null, false)]
    [InlineData("127.0.0.1", "10.44.0.4", null, false)]
    [InlineData("198.51.100.7", "10.44.0.4", null, false)]
    [InlineData("10.44.2.1", "10.44.0.4", null, false)]
    [InlineData("nonsense", "10.44.0.4", null, false)]
    // A stranger's page in the owner's browser: by a name of its own, or from its own origin.
    [InlineData("10.44.1.5", "evil.example.net", null, false)]
    [InlineData("10.44.1.5", "10.44.0.4", "https://evil.example.net", false)]
    [InlineData("10.44.1.5", "10.44.0.4", "null", false)]
    public async Task OnlyTheOwnersWireGuardNetworksGetTheFullView(string address, string host, string? origin, bool isOwner)
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await WaitAsync(client, Stranger, _ => true);

        var (_, list) = await GetAsync(client, PathToSites, address, host, origin);
        Assert.Equal(isOwner, list.GetProperty("owner").GetBoolean());
        Assert.Equal(isOwner ? 3 : 2, list.GetProperty("sites").GetArrayLength());
        var (status, _) = await GetAsync(client, "/api/v1/sites/safe.json", address, host, origin);
        Assert.Equal(isOwner ? HttpStatusCode.OK : HttpStatusCode.NotFound, status);
    }

    [Fact]
    public async Task AForwardedAddressIsBelievedOnlyFromAProxy()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await WaitAsync(client, Stranger, _ => true);
        var (_, list) = await GetAsync(client, PathToSites, Owner, peer: Stranger);
        Assert.False(list.GetProperty("owner").GetBoolean());
    }

    [Fact]
    public async Task TheLiveConnectionTellsEachOnlyWhatTheyMaySee()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        app.UseKestrel(0);
        using var client = app.CreateClient();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        await using var owner = Listen(client, Owner);
        await using var stranger = Listen(client, Stranger);
        await using var tricked = Listen(client, Owner, origin: "https://evil.example.net");
        foreach (var listener in new[] { owner, stranger, tricked })
        {
            await listener.ConnectAsync(deadline.Token);
        }

        await ReportAsync(client);
        clock.Advance(Look);
        var full = await owner.ReadSitesAsync(root => root.GetProperty("sites").GetArrayLength() > 0 && State(root, "shop") == "up", deadline.Token);
        Assert.Equal(["shop", "firm", "safe"], Aliases(full));
        foreach (var listener in new[] { stranger, tricked })
        {
            var told = await listener.ReadSitesAsync(root => State(root, "shop") == "up", deadline.Token);
            Assert.Equal(["shop", "firm"], Aliases(told));
            Assert.False(told.GetProperty("owner").GetBoolean());
            Assert.DoesNotContain("safe", told.GetRawText(), StringComparison.Ordinal);
            Assert.DoesNotContain("firm.example", told.GetRawText(), StringComparison.Ordinal);
            Assert.Equal(JsonValueKind.Null, Site(told, "firm").GetProperty("memory").ValueKind);
        }
    }

    [Fact]
    public async Task TwoFailedChecksInARowAreAnOutageAndOneGoodCheckEndsIt()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await CheckAsync(client, clock, Answered(Now));
        await CheckAsync(client, clock, Failed(clock.GetUtcNow(), "timeout", "ok"));
        // One is not an outage, but it is a check without an answer.
        var once = await WaitAsync(client, Stranger, root => Site(root, "shop").GetProperty("lastHour").GetProperty("checks").GetInt32() == 2);
        Assert.Equal("up", State(once, "shop"));
        Assert.Equal(JsonValueKind.Null, Site(once, "shop").GetProperty("lastCheck").GetProperty("milliseconds").ValueKind);
        Assert.Equal(1, Site(once, "shop").GetProperty("lastHour").GetProperty("answered").GetInt32());
        Assert.Equal(50, Site(once, "shop").GetProperty("days")[29].GetDouble());

        await CheckAsync(client, clock, Failed(clock.GetUtcNow()));
        var down = Site(await WaitAsync(client, Stranger, root => State(root, "shop") == "down"), "shop");
        Assert.Equal(Now.AddSeconds(15), down.GetProperty("since").GetDateTimeOffset());
        Assert.Equal("app", down.GetProperty("cause").GetString());

        await CheckAsync(client, clock, Failed(clock.GetUtcNow()));
        var back = clock.GetUtcNow();
        await CheckAsync(client, clock, Answered(back));
        var up = Site(await WaitAsync(client, Stranger, root => State(root, "shop") == "up"), "shop");
        Assert.Equal(back, up.GetProperty("since").GetDateTimeOffset());
        Assert.Equal(JsonValueKind.Null, up.GetProperty("cause").ValueKind);
        var (_, detail) = await GetAsync(client, "/api/v1/sites/shop.json", Stranger);
        var outage = Assert.Single(detail.GetProperty("outages").EnumerateArray());
        Assert.Equal(Now.AddSeconds(15), outage.GetProperty("startedAt").GetDateTimeOffset());
        Assert.Equal(back, outage.GetProperty("endedAt").GetDateTimeOffset());
        Assert.Equal("app", outage.GetProperty("cause").GetString());

        // Nobody checks any more: that is not known to be up, nor an outage.
        clock.Advance(TimeSpan.FromSeconds(90));
        var unknown = Site(await WaitAsync(client, Stranger, root => State(root, "shop") == "unknown"), "shop");
        Assert.Equal(JsonValueKind.Null, unknown.GetProperty("since").ValueKind);
    }

    [Fact]
    public async Task ASiteThatFailsItsFirstCheckIsNotShownAsWorking()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        // The first check of all, and the first after nobody looked for a while.
        foreach (var pause in new[] { 0, 600 })
        {
            clock.AdjustTime(clock.GetUtcNow().AddSeconds(pause));
            var first = clock.GetUtcNow();
            await CheckAsync(client, clock, Failed(first, "unreachable", "ok"));
            var down = Site(await WaitAsync(client, Stranger, root => State(root, "shop") == "down"), "shop");
            Assert.Equal(first, down.GetProperty("since").GetDateTimeOffset());
            Assert.Equal("edge", down.GetProperty("cause").GetString());

            // It was one failed check: with a good one after it there was no outage.
            await CheckAsync(client, clock, Answered(clock.GetUtcNow()));
            await WaitAsync(client, Stranger, root => State(root, "shop") == "up");
            var (_, detail) = await GetAsync(client, "/api/v1/sites/shop.json", Owner);
            Assert.Empty(detail.GetProperty("outages").EnumerateArray());
        }
    }

    [Fact]
    public async Task WhenTheChecksStopInAnOutageItIsToldAsFarAsItWasSeen()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await CheckAsync(client, clock, Failed(Now));
        await CheckAsync(client, clock, Failed(Now.AddSeconds(15)));
        Assert.Equal(JsonValueKind.Null, (await EndAsync()).ValueKind);

        clock.AdjustTime(Now.AddHours(10));
        clock.Advance(Look);
        await WaitAsync(client, Stranger, root => State(root, "shop") == "unknown");
        Assert.Equal(Now.AddSeconds(15), (await EndAsync()).GetDateTimeOffset());

        async Task<JsonElement> EndAsync()
        {
            var (_, detail) = await GetAsync(client, "/api/v1/sites/shop.json", Stranger);
            return Assert.Single(detail.GetProperty("outages").EnumerateArray()).GetProperty("endedAt");
        }
    }

    [Fact]
    public async Task TheListMovesOnWhenNoAgentReportsAnyMore()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await ReportAsync(client);
        clock.Advance(Look);
        await WaitAsync(client, Stranger, root => State(root, "shop") == "up");
        clock.Advance(TimeSpan.FromSeconds(90));
        await WaitAsync(client, Stranger, root => State(root, "shop") == "unknown");

        // The next day: the check is no longer one of the last hour, and its day no longer today.
        clock.AdjustTime(Now.AddDays(1));
        clock.Advance(Look);
        var shop = Site(await WaitAsync(client, Stranger, root => Site(root, "shop").GetProperty("lastHour").GetProperty("checks").GetInt32() == 0), "shop");
        Assert.Equal(JsonValueKind.Null, shop.GetProperty("days")[29].ValueKind);
        Assert.Equal(100, shop.GetProperty("days")[28].GetDouble());
    }

    // A stranger on the live connection sees when the list is sent, whatever is in it.
    [Fact]
    public async Task WhenTheListIsMadeAgainDoesNotDependOnAPrivateSitesMachine()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        await PostAsync(client, Sample(Now.AddSeconds(-80), containers: new JsonObject { ["k-safe"] = Container("1.21.4") }), fromEdge: true);
        await PostAsync(client, Sample(Now, new JsonObject { ["shop"] = SiteSamples.Site(Answered(Now)) }));
        await using var scope = app.Services.CreateAsyncScope();
        var projection = await scope.ServiceProvider.GetRequiredService<SitesProjection>().ReadAsync(Now, CancellationToken.None);
        Assert.NotNull(projection.Sites.Single(site => site.Alias == "safe").Memory);
        Assert.Equal(Now.AddMinutes(1), projection.FreshUntil);
        var later = await scope.ServiceProvider.GetRequiredService<SitesProjection>().ReadAsync(Now.AddSeconds(40), CancellationToken.None);
        Assert.Equal(Now.AddSeconds(90), later.FreshUntil);
    }

    [Fact]
    public async Task AnImpossibleReadingOfOneMachineDoesNotStopTheReceiver()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await PostAsync(client, Sample(Now, new JsonObject { ["shop"] = SiteSamples.Site(Answered(Now)) }, new JsonObject
        {
            ["k-shop-web"] = Container("abcdef1", memory: long.MaxValue),
            ["k-shop-db"] = Container("17.2", memory: long.MaxValue),
        }));
        clock.Advance(Look);
        var shop = Site(await WaitAsync(client, Owner, root => State(root, "shop") == "up"), "shop");
        Assert.Equal(JsonValueKind.Null, shop.GetProperty("memory").ValueKind);
        Assert.Equal("abcdef1", shop.GetProperty("version").GetProperty("name").GetString());
    }

    [Fact]
    public async Task AReaderWhoLeavesDoesNotTakeTheAnswerAlong()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now), dashboard: Catalog());
        var answers = app.Services.GetRequiredService<SiteAnswers>();
        using var leaves = new CancellationTokenSource();
        var made = new TaskCompletionSource<string>();
        var reads = 0;
        var first = AskAsync(leaves.Token);
        await leaves.CancelAsync();
        // Somebody who waited for it and left is let go.
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => AskAsync(leaves.Token));
        var second = AskAsync(CancellationToken.None);
        made.SetResult("an answer");
        Assert.Equal(["an answer", "an answer"], [await first, await second]);
        Assert.Equal(1, reads);

        Task<string> AskAsync(CancellationToken cancellationToken) => answers.GetAsync(("shop", "30d"), TimeSpan.FromMinutes(1), token =>
        {
            reads++;
            return made.Task.WaitAsync(token);
        }, cancellationToken);
    }

    [Theory]
    [InlineData("unreachable", "ok", "edge")]
    [InlineData("unreachable", "unreachable", "edge")]
    [InlineData("certificate", "ok", "certificate")]
    [InlineData("status", "ok", "path")]
    [InlineData("timeout", "timeout", "app")]
    [InlineData("status", null, "app")]
    public async Task TheTwoQuestionsSayWhereItBroke(string edge, string? direct, string cause)
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await PostAsync(client, Sample(Now, new JsonObject
        {
            ["shop"] = SiteSamples.Site(Failed(Now.AddSeconds(-15), edge, direct), Failed(Now, edge, direct)),
            ["firm"] = SiteSamples.Site(Failed(Now.AddSeconds(-15), edge, direct), Failed(Now, edge, direct)),
        }));
        clock.Advance(Look);
        var snapshot = await WaitAsync(client, Stranger, root => State(root, "shop") == "down");
        Assert.Equal(cause, Site(snapshot, "shop").GetProperty("cause").GetString());
        Assert.Equal("down", State(snapshot, "firm"));
        Assert.Equal(JsonValueKind.Null, Site(snapshot, "firm").GetProperty("cause").ValueKind);
        var (_, detail) = await GetAsync(client, "/api/v1/sites/firm.json", Stranger);
        Assert.Equal(JsonValueKind.Null, detail.GetProperty("outages")[0].GetProperty("cause").ValueKind);
        var (_, full) = await GetAsync(client, "/api/v1/sites/firm.json", Owner);
        Assert.Equal(cause, full.GetProperty("outages")[0].GetProperty("cause").GetString());
    }

    [Fact]
    public async Task AnOutageTellsWhatStandsInTheWayNowAndRemembersWhatBrokeFirst()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await CheckAsync(client, clock, Failed(Now, "unreachable"));
        await CheckAsync(client, clock, Failed(clock.GetUtcNow(), "unreachable"));
        await WaitAsync(client, Owner, root => Cause(root) == "edge");

        // The edge is back, and the app behind it is not: it is still the same outage.
        await CheckAsync(client, clock, Failed(clock.GetUtcNow(), "status"));
        var snapshot = await WaitAsync(client, Owner, root => Cause(root) == "app");
        Assert.Equal("down", State(snapshot, "shop"));
        Assert.Equal(Now, Site(snapshot, "shop").GetProperty("since").GetDateTimeOffset());
        var (_, detail) = await GetAsync(client, "/api/v1/sites/shop.json", Owner);
        var outage = Assert.Single(detail.GetProperty("outages").EnumerateArray());
        Assert.Equal(Now, outage.GetProperty("startedAt").GetDateTimeOffset());
        Assert.Equal("edge", outage.GetProperty("cause").GetString());

        static string? Cause(JsonElement root) => Site(root, "shop").GetProperty("cause").GetString();
    }

    // The agent keeps what it could not send, sends the newest first and the rest after it, and repeats each check.
    // However they come, the days and the breaks must be those of the same checks in order.
    [Theory]
    [InlineData(1)]
    [InlineData(2)]
    [InlineData(3)]
    public async Task ChecksThatComeLateTwiceOrOutOfOrderCountOnceAndInTheirPlace(int seed)
    {
        var random = new Random(seed);
        var start = Now.AddHours(-13);
        var at = start;
        var checks = new List<(DateTimeOffset At, bool Failed)>();
        var fails = false;
        while (checks.Count < 160)
        {
            fails = random.Next(5) == 0 ? !fails : fails;
            checks.Add((at, fails));
            // Now and then a silence, some of just the length that still counts as none.
            at = at.AddSeconds(random.Next(12) switch { 0 => 400, 1 => 120, 2 => 121, _ => 15 });
        }

        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        var parcels = checks.Chunk(3).Concat(checks.Chunk(4)).ToArray();
        random.Shuffle(parcels);
        foreach (var parcel in parcels)
        {
            await PostAsync(client, Sample(Now, new JsonObject
            {
                ["shop"] = SiteSamples.Site([.. parcel.Select(check => check.Failed ? Failed(check.At) : Answered(check.At, wait: check.At.Second))]),
            }));
        }

        await using var scope = app.Services.CreateAsyncScope();
        var database = scope.ServiceProvider.GetRequiredService<TelemetryDbContext>();
        var stored = await database.SiteChecks.AsNoTracking().OrderBy(check => check.At).ToListAsync();
        Assert.Equal(checks.Select(check => check.At.ToUnixTimeSeconds()), stored.Select(check => check.At));
        var expected = SiteBreak.Fold(previous: null, open: null, stored);
        Assert.Contains(expected, item => item.IsOutage);
        Assert.Contains(expected, item => !item.IsOutage);
        var breaks = await database.SiteBreaks.AsNoTracking().OrderBy(item => item.StartedAt).ToListAsync();
        Assert.Equal(expected.Select(Describe), breaks.Select(Describe));
        var days = await database.SiteDays.AsNoTracking().OrderBy(day => day.Day).ToListAsync();
        Assert.Equal(checks.Count, days.Sum(day => day.Checks));
        Assert.Equal(checks.Count(check => !check.Failed), days.Sum(day => day.Answered));
        Assert.Equal(start.ToUnixTimeSeconds(), days[0].FirstAt);
        Assert.Equal(stored.Min(check => check.Microseconds), days.Min(day => day.FastestMicroseconds));
        Assert.Equal(stored.Max(check => check.Microseconds), days.Max(day => day.SlowestMicroseconds));

        static string Describe(SiteBreak item) => $"{item.StartedAt} {item.LastFailedAt} {item.EndedAt} {item.Cause}";
    }

    [Fact]
    public async Task TheRecordsCountOnlyTimeInWhichSomebodyChecked()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        // Two hours of checks, five hours of nothing, and one hour up to now.
        var early = Enumerable.Range(0, 121).Select(minute => Now.AddHours(-8).AddMinutes(minute));
        var late = Enumerable.Range(0, 61).Select(minute => Now.AddHours(-1).AddMinutes(minute));
        foreach (var parcel in early.Concat(late).Chunk(4))
        {
            await PostAsync(client, Sample(Now, new JsonObject
            {
                ["shop"] = SiteSamples.Site([.. parcel.Select(at => Answered(at, wait: at == Now.AddHours(-7) ? 1 : at == Now ? 500 : 10))]),
            }));
        }

        clock.Advance(Look);
        var (_, detail) = await GetAsync(client, "/api/v1/sites/shop.json", Owner);
        var records = detail.GetProperty("records");
        Assert.Equal(Now.AddHours(-8), records.GetProperty("countingSince").GetDateTimeOffset());
        Assert.Equal(11, records.GetProperty("fastest").GetProperty("milliseconds").GetDouble());
        Assert.Equal(Now.AddHours(-7), records.GetProperty("fastest").GetProperty("at").GetDateTimeOffset());
        Assert.Equal(510, records.GetProperty("slowest").GetProperty("milliseconds").GetDouble());
        Assert.Equal(Now.AddHours(-8), records.GetProperty("longestRun").GetProperty("startedAt").GetDateTimeOffset());
        Assert.Equal(Now.AddHours(-6), records.GetProperty("longestRun").GetProperty("endedAt").GetDateTimeOffset());
        Assert.Empty(detail.GetProperty("outages").EnumerateArray());
        // The run that is shown as going on began after the silence.
        var snapshot = await WaitAsync(client, Owner, root => State(root, "shop") == "up");
        Assert.Equal(Now.AddHours(-1), Site(snapshot, "shop").GetProperty("since").GetDateTimeOffset());
    }

    [Fact]
    public async Task AWindowOfTheAnswerTimesIsCountedInStepsWithItsMiddleAndNineOfTen()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        // Ten answers of 10, 20 … 100 ms and a failure, all in the minute before this one.
        var minute = Now.AddMinutes(-1);
        var checks = Enumerable.Range(1, 10).Select(index => Answered(minute.AddSeconds(index), wait: index * 10 - 10))
            .Append(Failed(minute.AddSeconds(30))).ToArray();
        foreach (var parcel in checks.Chunk(4))
        {
            await PostAsync(client, Sample(Now, new JsonObject { ["shop"] = SiteSamples.Site(parcel) }));
        }

        var (_, hour) = await GetAsync(client, "/api/v1/sites/shop/1h.json", Stranger);
        Assert.Equal(60, hour.GetProperty("bucketSeconds").GetInt32());
        Assert.Equal(60, hour.GetProperty("buckets").GetArrayLength());
        Assert.Equal(Now, hour.GetProperty("buckets")[59].GetProperty("startedAt").GetDateTimeOffset());
        Assert.Equal(0, hour.GetProperty("buckets")[59].GetProperty("checks").GetInt32());
        Assert.Equal(JsonValueKind.Null, hour.GetProperty("buckets")[59].GetProperty("median").ValueKind);
        var bucket = hour.GetProperty("buckets")[58];
        Assert.Equal(11, bucket.GetProperty("checks").GetInt32());
        Assert.Equal(1, bucket.GetProperty("failed").GetInt32());
        // 10, 20 … 100 ms: a time on a border is in the step above it.
        var edges = hour.GetProperty("edges").EnumerateArray().Select(edge => edge.GetInt32()).ToArray();
        var steps = bucket.GetProperty("steps").EnumerateArray().Select(step => step.GetInt32()).ToArray();
        Assert.Equal(edges.Length + 1, steps.Length);
        Assert.Equal(10, steps.Sum());
        Assert.Equal(1, steps[2]);
        Assert.Equal(50, bucket.GetProperty("median").GetDouble());
        Assert.Equal(90, bucket.GetProperty("p90").GetDouble());

        foreach (var (window, buckets, seconds) in new[] { ("24h", 96, 900), ("7d", 84, 7200), ("30d", 60, 43200) })
        {
            var (_, history) = await GetAsync(client, $"/api/v1/sites/shop/{window}.json", Owner);
            Assert.Equal(buckets, history.GetProperty("buckets").GetArrayLength());
            Assert.Equal(seconds, history.GetProperty("bucketSeconds").GetInt32());
            Assert.Equal(11, history.GetProperty("buckets").EnumerateArray().Sum(item => item.GetProperty("checks").GetInt32()));
        }

        Assert.Equal(HttpStatusCode.NotFound, (await GetAsync(client, "/api/v1/sites/shop/2h.json", Owner)).Status);
    }

    [Fact]
    public async Task ARestartLosesNoCheckAndInventsNoReading()
    {
        var clock = new FakeTimeProvider(Now);
        await using (var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog()))
        {
            using var before = app.CreateClient();
            await ReportAsync(before);
        }

        await using var restarted = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(restarted);
        using var client = peered.CreateClient();
        var shop = Site(await WaitAsync(client, Owner, root => State(root, "shop") == "up"), "shop");
        Assert.Equal(20, shop.GetProperty("lastCheck").GetProperty("milliseconds").GetDouble());
        Assert.Equal(JsonValueKind.Null, shop.GetProperty("lastCheck").GetProperty("parts").ValueKind);
        Assert.Equal(JsonValueKind.Null, shop.GetProperty("memory").ValueKind);
        Assert.Equal(JsonValueKind.Null, shop.GetProperty("certificateExpiresAt").ValueKind);
        var (_, detail) = await GetAsync(client, "/api/v1/sites/shop.json", Owner);
        Assert.All(detail.GetProperty("containers").EnumerateArray(), item => Assert.Equal("unknown", item.GetProperty("state").GetString()));
    }

    [Fact]
    public async Task TheSectionsAreNotKeptInTheRawSampleAndOnlyTheCheckersChecksAreBelieved()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        var shop = new JsonObject { ["shop"] = SiteSamples.Site(Answered(Now)), ["unlisted"] = SiteSamples.Site(Answered(Now)) };
        await PostAsync(client, Sample(Now, shop), fromEdge: true);
        await using var scope = app.Services.CreateAsyncScope();
        var database = scope.ServiceProvider.GetRequiredService<TelemetryDbContext>();
        Assert.Empty(await database.SiteChecks.ToListAsync());

        // One from further ahead than the receiver's clock allows, and one older than it accepts samples from.
        shop["shop"]!["checks"]!.AsArray().Add(Answered(Now.AddMinutes(6)));
        shop["shop"]!["checks"]!.AsArray().Add(Answered(Now.AddDays(-8)));
        await PostAsync(client, Sample(Now, shop, new JsonObject { ["k-shop-web"] = Container("abcdef1") }));
        var check = Assert.Single(await database.SiteChecks.AsNoTracking().ToListAsync());
        Assert.Equal(("shop", Now.ToUnixTimeSeconds()), (check.Site, check.At));

        var payloads = await database.Samples.AsNoTracking().Select(sample => sample.Payload).ToListAsync();
        Assert.Equal(2, payloads.Count);
        foreach (var payload in payloads)
        {
            var values = JsonDocument.Parse(payload).RootElement.GetProperty("values");
            Assert.False(values.TryGetProperty("sites", out _) || values.TryGetProperty("siteContainers", out _));
            Assert.Equal(42, values.GetProperty("uptimeSeconds").GetInt32());
        }
    }

    [Fact]
    public async Task OldChecksGoAndTheNewestStays()
    {
        var clock = new FakeTimeProvider(Now.AddDays(-40));
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, runRetentionWorker: false, dashboard: Catalog());
        using var client = app.CreateClient();
        await PostAsync(client, Sample(clock.GetUtcNow(), new JsonObject
        {
            ["shop"] = SiteSamples.Site(Answered(clock.GetUtcNow().AddSeconds(-15)), Answered(clock.GetUtcNow())),
        }));
        // AdjustTime, not Advance: the timers would tick through every two seconds of those days.
        clock.AdjustTime(Now);
        await using var scope = app.Services.CreateAsyncScope();
        var database = scope.ServiceProvider.GetRequiredService<TelemetryDbContext>();
        await scope.ServiceProvider.GetRequiredService<SiteRetention>().RunAsync(CancellationToken.None);
        Assert.Equal(Now.AddDays(-40).ToUnixTimeSeconds(), Assert.Single(await database.SiteChecks.AsNoTracking().ToListAsync()).At);

        // The forty days without a check are a silence, not a run of good ones.
        await PostAsync(client, Sample(Now, new JsonObject { ["shop"] = SiteSamples.Site(Answered(Now)) }));
        var silence = Assert.Single(await database.SiteBreaks.AsNoTracking().ToListAsync());
        Assert.Equal((Now.AddDays(-40).ToUnixTimeSeconds(), Now.ToUnixTimeSeconds()), (silence.StartedAt, silence.EndedAt));
        await scope.ServiceProvider.GetRequiredService<SiteRetention>().RunAsync(CancellationToken.None);
        Assert.Single(await database.SiteChecks.AsNoTracking().ToListAsync());
        Assert.Equal(2, await database.SiteDays.CountAsync());
        clock.AdjustTime(Now.AddDays(401));
        await scope.ServiceProvider.GetRequiredService<SiteRetention>().RunAsync(CancellationToken.None);
        Assert.Equal((0, 0), (await database.SiteDays.CountAsync(), await database.SiteBreaks.CountAsync()));
    }

    [Fact]
    public async Task AnOutageIsKeptAsLongAsItsDay()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, runRetentionWorker: false, dashboard: Catalog());
        using var client = app.CreateClient();
        await using var scope = app.Services.CreateAsyncScope();
        var database = scope.ServiceProvider.GetRequiredService<TelemetryDbContext>();
        // Early on the oldest day that is still counted, and late on the one before it.
        var day = Now.Date.AddDays(-400);
        var hours = new[] { -1, 6 };
        database.SiteBreaks.AddRange(hours.Select(hour => new DateTimeOffset(day.AddHours(hour), TimeSpan.Zero).ToUnixTimeSeconds())
            .Select(at => new SiteBreak { Site = "shop", StartedAt = at - 60, LastFailedAt = at - 15, EndedAt = at, Cause = SiteFailure.App }));
        await database.SaveChangesAsync();
        await scope.ServiceProvider.GetRequiredService<SiteRetention>().RunAsync(CancellationToken.None);
        var kept = Assert.Single(await database.SiteBreaks.AsNoTracking().ToListAsync());
        Assert.Equal(new DateTimeOffset(day.AddHours(6), TimeSpan.Zero).ToUnixTimeSeconds(), kept.EndedAt);
    }

    [Fact]
    public async Task WhatTheAgentsOwnCollectorsReadIsAccepted()
    {
        var catalog = Catalog();
        catalog["Dashboard:SiteCounter"] = "demo-a";
        await using var app = new PulseApiFactory(DatabasePath, dashboard: catalog);
        app.UseKestrel(0);
        using var client = app.CreateClient();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        await PythonAgentFixture.SendAsync(client.BaseAddress!, deadline.Token, applicationsDirectory: Path.Combine(_temporary.FullName, "agent-files"));

        await using var owner = Listen(client, Owner);
        // The count of the visits is taken out of the sample after the checks.
        var shop = Site(await WaitAsync(client, Owner, root => State(root, "shop") == "up"
            && Site(root, "shop").GetProperty("traffic").ValueKind == JsonValueKind.Object), "shop");
        Assert.Equal(12, shop.GetProperty("lastCheck").GetProperty("milliseconds").GetDouble());
        Assert.Equal(1.5, shop.GetProperty("lastCheck").GetProperty("parts").GetProperty("lookup").GetDouble());
        Assert.Equal(2099, shop.GetProperty("certificateExpiresAt").GetDateTimeOffset().Year);
        // Stopped, so it has no memory and has not been running since any time.
        Assert.Equal(JsonValueKind.Null, shop.GetProperty("memory").ValueKind);
        Assert.Equal(JsonValueKind.Null, shop.GetProperty("runningSince").ValueKind);
        Assert.Equal("abcdef1", shop.GetProperty("version").GetProperty("name").GetString());
        // As the agent's own counter counted the edge's lines.
        var traffic = shop.GetProperty("traffic");
        Assert.Equal("""{"answered":2,"moved":1,"missing":1,"failed":0}""", traffic.GetProperty("lastHour").GetRawText());
        Assert.Equal("""{"people":1,"bots":1,"own":1}""", traffic.GetProperty("lastDay").GetRawText());
        var recent = traffic.GetProperty("recent").EnumerateArray().ToArray();
        Assert.Equal(4, recent.Length);
        // Every visitor's request has its country, an address of no known country ZZ; the lab's own has none.
        Assert.Equal(["BG", "BG", "ZZ", null], recent.Select(request => request.GetProperty("country").GetString()));
        Assert.Equal(12.5, recent[0].GetProperty("milliseconds").GetDouble());
        var (_, detail) = await GetAsync(client, "/api/v1/sites/shop.json", Owner);
        Assert.Equal("""[{"country":"BG","people":1}]""", detail.GetProperty("visits").GetProperty("countries").GetRawText());
    }

    [Fact]
    public async Task WithoutSitesTheListIsEmpty()
    {
        await using var app = new PulseApiFactory(DatabasePath);
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        Assert.Empty((await WaitAsync(client, Owner, _ => true)).GetProperty("sites").EnumerateArray());
    }

    [Theory]
    [InlineData("Dashboard:Sites:1:Alias", "shop")]
    [InlineData("Dashboard:Sites:1:Alias", "Not An Alias")]
    [InlineData("Dashboard:Sites:1:Name", null)]
    [InlineData("Dashboard:Sites:1:Icon", "skull")]
    [InlineData("Dashboard:Sites:1:Node", "elsewhere")]
    [InlineData("Dashboard:Sites:1:Url", "http://firm.example.test/")]
    // A site whose visibility is not said, or misspelt, must not come out as public.
    [InlineData("Dashboard:Sites:2:Access", null)]
    [InlineData("Dashboard:Sites:2:Access", "Private")]
    [InlineData("Dashboard:Sites:1:Detail", null)]
    // Only a private site that shows its status alone can be listed; the rest of the values are not a yes or a no.
    [InlineData("Dashboard:Sites:2:Listed", "true")]
    [InlineData("Dashboard:Sites:1:Listed", "true")]
    [InlineData("Dashboard:Sites:2:Listed", "yes")]
    [InlineData("Dashboard:Sites:0:Containers:1:Node", "elsewhere")]
    [InlineData("Dashboard:Sites:0:Containers:1:Main", "true")]
    [InlineData("Dashboard:SiteChecker", null)]
    [InlineData("Dashboard:SiteChecker", "nobody")]
    // Visits counted without the edge that counts them would be zeros nobody counted.
    [InlineData("Dashboard:SiteCounter", null)]
    [InlineData("Dashboard:SiteCounter", "nobody")]
    [InlineData("Dashboard:Sites:0:Visits", "yes")]
    [InlineData("Dashboard:SiteHome", "bg")]
    [InlineData("Dashboard:SiteHome", "BGR")]
    [InlineData("Dashboard:OwnerNetworks:0", "0.0.0.0/0")]
    [InlineData("Dashboard:OwnerNetworks:0", "10.0.0.0/7")]
    [InlineData("Dashboard:OwnerNetworks:0", "198.51.100.0/24")]
    [InlineData("Dashboard:OwnerNetworks:0", "everybody")]
    // The owner's names are full host names: a bare word or an address is a mistake, not a name.
    [InlineData("Dashboard:OwnerNames:0", "mine")]
    [InlineData("Dashboard:OwnerNames:0", "10.44.0.4")]
    [InlineData("Dashboard:OwnerNames:0", "not a name")]
    [InlineData("Dashboard:OwnerNames:0", "")]
    public async Task AnInvalidCatalogStopsTheReceiver(string key, string? value)
    {
        var catalog = Catalog();
        catalog[key] = value;
        await using var app = new PulseApiFactory(DatabasePath, dashboard: catalog);
        var error = Assert.Throws<InvalidOperationException>(() => app.CreateClient());
        Assert.StartsWith("Dashboard ", error.Message, StringComparison.Ordinal);
    }

    public void Dispose() => _temporary.Delete(recursive: true);

    private static PulseEvents Listen(HttpClient client, string forwardedFor, string? origin = null)
    {
        var headers = new Dictionary<string, string>(StringComparer.Ordinal) { ["X-Forwarded-For"] = forwardedFor };
        if (origin is not null)
        {
            headers["Origin"] = origin;
        }

        return new PulseEvents(client.BaseAddress!, headers);
    }

    // One good check of each of the three sites, and the readings of their containers from the two machines.
    private static async Task ReportAsync(HttpClient client)
    {
        await PostAsync(client, Sample(Now, containers: new JsonObject { ["k-safe"] = Container("1.21.4") }), fromEdge: true);
        await PostAsync(client, Sample(Now, new JsonObject
        {
            ["shop"] = SiteSamples.Site(Answered(Now)),
            ["firm"] = SiteSamples.Site(Answered(Now)),
            ["safe"] = SiteSamples.Site(Answered(Now, direct: null)),
        }, new JsonObject
        {
            ["k-shop-web"] = Container("abcdef1"),
            ["k-shop-db"] = Container("17.2", memory: 2000),
            ["k-firm-web"] = Container("1234567"),
        }));
    }

    private static async Task CheckAsync(HttpClient client, FakeTimeProvider clock, JsonObject check)
    {
        await PostAsync(client, Sample(clock.GetUtcNow(), new JsonObject { ["shop"] = SiteSamples.Site(check) }));
        clock.Advance(TimeSpan.FromSeconds(15));
    }

    private static string Without(JsonElement body, string name)
    {
        var kept = JsonObject.Create(body)!;
        kept.Remove(name);
        return kept.ToJsonString();
    }
}
