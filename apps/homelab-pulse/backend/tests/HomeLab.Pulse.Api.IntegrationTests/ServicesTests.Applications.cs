using System.Text.Json;
using Microsoft.Extensions.Time.Testing;
using Xunit;

namespace HomeLab.Pulse.Api.IntegrationTests;

public sealed partial class ServicesTests
{
    [Fact]
    public async Task ApplicationsRaiseOnlyWhatTwoReadingsInARowAgreeOn()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: ApplicationCatalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);

        async Task<JsonElement> ReportAsync(int minute, int running, int paused = 0, int unhealthy = 0)
        {
            var at = Now.AddMinutes(minute);
            clock.Advance(at - clock.GetUtcNow() + TimeSpan.FromSeconds(1));
            await PostAsync(client, Sample(at, additional: new Dictionary<string, object>(StringComparer.Ordinal)
            {
                ["dockerApplications"] = new Dictionary<string, object>(StringComparer.Ordinal)
                {
                    ["a-private-shop"] = AppReading(at, running, paused, unhealthy),
                    ["a-hidden"] = AppReading(at, running: 9),
                },
                ["dockerWorkloads"] = new Dictionary<string, object>(StringComparer.Ordinal)
                {
                    ["private-workload"] = Workload(at, restartCount: 7),
                },
            }));
            clock.Advance(TimeSpan.FromSeconds(2));
            return await WaitAsync(client, root => At(root, "applications", "shop") == at);
        }

        var healthy = await ReportAsync(0, running: 2);
        var metrics = Metrics(healthy, "applications", "shop");
        Assert.Equal(2, metrics.GetProperty("expectedContainers").GetInt32());
        Assert.Equal(2, metrics.GetProperty("runningContainers").GetInt32());
        Assert.Equal(300, metrics.GetProperty("memoryUsageBytes").GetInt64());
        Assert.False(metrics.TryGetProperty("problem", out _));
        Assert.Empty(Signals(healthy, "applications", "shop"));
        // The same alias as a docker workload keeps its own reading.
        Assert.Equal(7, Metrics(healthy, "dockerWorkloads", "shop").GetProperty("restartCount").GetInt64());

        // One short reading, as while a deploy replaces containers, raises nothing.
        Assert.Empty(Signals(await ReportAsync(1, running: 1), "applications", "shop"));
        var degraded = await ReportAsync(2, running: 0);
        Assert.Equal("application.degraded", SignalKey(degraded, "applications", "shop"));
        var down = await ReportAsync(3, running: 0);
        Assert.Equal("application.down", SignalKey(down, "applications", "shop"));
        Assert.Equal("critical", Service(down, "applications", "shop").GetProperty("signals")[0].GetProperty("severity").GetString());

        // A writer paused by a backup is not a problem; an unhealthy member is.
        await ReportAsync(4, running: 1, paused: 1);
        Assert.Empty(Signals(await ReportAsync(5, running: 1, paused: 1), "applications", "shop"));
        await ReportAsync(6, running: 2, unhealthy: 1);
        var unhealthy = await ReportAsync(7, running: 2, unhealthy: 1);
        Assert.Equal("application.degraded", SignalKey(unhealthy, "applications", "shop"));
        foreach (var marker in new[] { "a-private", "a-hidden", "private-workload" })
        {
            Assert.DoesNotContain(marker, unhealthy.GetRawText(), StringComparison.Ordinal);
        }
    }

    [Fact]
    public async Task AnApplicationWithoutASnapshotIsReportedUnavailable()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: ApplicationCatalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);
        await PostAsync(client, Sample(Now, additional: new Dictionary<string, object>(StringComparer.Ordinal)
        {
            ["dockerApplications"] = new Dictionary<string, object>(StringComparer.Ordinal)
            {
                ["a-private-shop"] = new { status = "unavailable" },
            },
            ["releases"] = new Dictionary<string, object>(StringComparer.Ordinal)
            {
                ["r-private-site"] = new { status = "unavailable", observedAt = Now.UtcDateTime },
            },
        }));
        clock.Advance(TimeSpan.FromSeconds(2));
        var snapshot = await WaitAsync(client, root => Status(root, "applications", "shop") == "unavailable");
        Assert.Equal("unavailable", Status(snapshot, "releases", "site"));
    }

    [Fact]
    public async Task ReleasesPublishFailuresOnlyWhereTheCatalogAllowsThem()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: ApplicationCatalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);

        async Task<JsonElement> ReportAsync(int minute, string state, DateTimeOffset checkedAt)
        {
            var at = Now.AddMinutes(minute);
            clock.Advance(at - clock.GetUtcNow() + TimeSpan.FromSeconds(1));
            var reading = new
            {
                status = "available",
                observedAt = at.UtcDateTime,
                commit = "1111111",
                releasedAt = Now.AddHours(-1).UtcDateTime,
                checkedAt = checkedAt.UtcDateTime,
                state,
                candidate = "2222222",
                events = new object[]
                {
                    new { at = Now.AddMinutes(-5).UtcDateTime, @event = "rolled-back", commit = "2222222" },
                    new { at = Now.AddMinutes(-9).UtcDateTime, @event = "refused", commit = "3333333", reason = "unsigned" },
                    new { at = Now.AddHours(-1).UtcDateTime, @event = "deployed", commit = "1111111" },
                },
            };
            await PostAsync(client, Sample(at, additional: new Dictionary<string, object>(StringComparer.Ordinal)
            {
                ["releases"] = new Dictionary<string, object>(StringComparer.Ordinal)
                {
                    ["r-private-site"] = reading,
                    ["r-private-pulse"] = reading,
                },
            }));
            clock.Advance(TimeSpan.FromSeconds(2));
            return await WaitAsync(client, root => At(root, "releases", "pulse") == at);
        }

        var rolledBack = await ReportAsync(0, "rolled-back", Now);
        var site = Metrics(rolledBack, "releases", "site");
        Assert.Equal("1111111", site.GetProperty("commit").GetString());
        Assert.Equal(Now.AddHours(-1), site.GetProperty("releasedAt").GetDateTimeOffset());
        Assert.Equal(JsonValueKind.Null, site.GetProperty("state").ValueKind);
        Assert.Equal(JsonValueKind.Null, site.GetProperty("candidate").ValueKind);
        Assert.Equal(["deployed"], site.GetProperty("events").EnumerateArray().Select(item => item.GetProperty("event").GetString()));
        Assert.Empty(Signals(rolledBack, "releases", "site"));

        var pulse = Metrics(rolledBack, "releases", "pulse");
        Assert.Equal("rolled-back", pulse.GetProperty("state").GetString());
        Assert.Equal("2222222", pulse.GetProperty("candidate").GetString());
        Assert.Equal("unsigned", pulse.GetProperty("events")[1].GetProperty("reason").GetString());
        Assert.Equal("release.rolled_back", SignalKey(rolledBack, "releases", "pulse"));

        var refused = await ReportAsync(1, "refused", Now);
        Assert.Equal("info", Service(refused, "releases", "pulse").GetProperty("signals")[0].GetProperty("severity").GetString());

        // A deployer that has not looked for a quarter of an hour is stuck, unless it is deploying.
        var overdue = await ReportAsync(20, "live", Now);
        Assert.Equal("release.not_checked", SignalKey(overdue, "releases", "pulse"));
        Assert.Equal("release.not_checked", SignalKey(overdue, "releases", "site"));
        var deploying = await ReportAsync(21, "deploying", Now);
        Assert.Empty(Signals(deploying, "releases", "pulse"));
        Assert.Empty(Signals(deploying, "releases", "site"));
        Assert.DoesNotContain("r-private", deploying.GetRawText(), StringComparison.Ordinal);
    }

    [Fact]
    public async Task HiddenFailuresDoNotPushReleasesOutOfThePublicLog()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: ApplicationCatalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);

        // Newest first: four failures, then four releases, as the agent sends them.
        var events = Enumerable.Range(1, 4)
            .Select(index => (object)new { at = Now.AddMinutes(-index).UtcDateTime, @event = "ci-failed", commit = "2222222" })
            .Concat(Enumerable.Range(5, 4)
                .Select(index => (object)new { at = Now.AddMinutes(-index).UtcDateTime, @event = "deployed", commit = "1111111" }))
            .ToArray();
        var reading = new { status = "available", observedAt = Now.UtcDateTime, state = "ci-failed", events };
        await PostAsync(client, Sample(Now, additional: new Dictionary<string, object>(StringComparer.Ordinal)
        {
            ["releases"] = new Dictionary<string, object>(StringComparer.Ordinal)
            {
                ["r-private-site"] = reading,
                ["r-private-pulse"] = reading,
            },
        }));
        clock.Advance(TimeSpan.FromSeconds(2));
        var snapshot = await WaitAsync(client, root => Status(root, "releases", "pulse") == "available");

        static IEnumerable<string?> Names(JsonElement metrics) =>
            metrics.GetProperty("events").EnumerateArray().Select(item => item.GetProperty("event").GetString());
        Assert.Equal(Enumerable.Repeat("deployed", 4), Names(Metrics(snapshot, "releases", "site")));
        Assert.Equal(Enumerable.Repeat("ci-failed", 4), Names(Metrics(snapshot, "releases", "pulse")));
    }

    [Fact]
    public async Task TheProductionCollectorsReportApplicationsAndReleasesTheReceiverAccepts()
    {
        await using var app = new PulseApiFactory(DatabasePath, dashboard: ApplicationCatalog("demo-a"));
        app.UseKestrel(0);
        using var client = app.CreateClient();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var fixtures = Path.Combine(_temporary.FullName, "agent-files");
        await PythonAgentFixture.SendAsync(client.BaseAddress!, deadline.Token, applicationsDirectory: fixtures);

        var snapshot = await WaitAsync(client, root => Status(root, "applications", "shop") == "available");
        Assert.Equal(2, Metrics(snapshot, "applications", "shop").GetProperty("runningContainers").GetInt32());
        var release = Metrics(snapshot, "releases", "pulse");
        Assert.Equal("bbbbbbb", release.GetProperty("commit").GetString());
        Assert.Equal("live", release.GetProperty("state").GetString());
        Assert.Equal("refused", release.GetProperty("events")[1].GetProperty("event").GetString());
    }

    [Theory]
    [InlineData("Dashboard:PublicApplications:shop:Containers", "0")]
    [InlineData("Dashboard:PublicApplications:shop:Containers", null)]
    [InlineData("Dashboard:PublicReleases:site:Detail", "some")]
    [InlineData("Dashboard:PublicReleases:site:Source", null)]
    [InlineData("Dashboard:PublicReleases:a-private-shop:Node", "public-edge")]
    [InlineData("Dashboard:PublicReleases:site:Source", "r-private-pulse")]
    public async Task InvalidApplicationOrReleaseEntriesFailStartup(string key, string? value)
    {
        var catalog = ApplicationCatalog();
        catalog[key] = value;
        if (key.Contains("a-private-shop", StringComparison.Ordinal))
        {
            catalog["Dashboard:PublicReleases:a-private-shop:Source"] = "r-other";
            catalog["Dashboard:PublicReleases:a-private-shop:Detail"] = "all";
        }

        await using var app = new PulseApiFactory(DatabasePath, dashboard: catalog);
        var error = Assert.Throws<InvalidOperationException>(() => app.CreateClient());
        Assert.StartsWith("Dashboard services require", error.Message, StringComparison.Ordinal);
    }

    private static JsonElement.ArrayEnumerator Signals(JsonElement root, string kind, string alias) =>
        Service(root, kind, alias).GetProperty("signals").EnumerateArray();

    private static object AppReading(DateTimeOffset at, int running, int paused = 0, int unhealthy = 0) => new
    {
        status = "available",
        observedAt = at.UtcDateTime,
        containers = running + paused,
        running,
        paused,
        unhealthy,
        restartCount = 0,
        memoryUsageBytes = 300,
        cpuUsageCores = 0.5,
    };

    private static Dictionary<string, string?> ApplicationCatalog(string agent = "demo-a") => new(StringComparer.Ordinal)
    {
        [$"Dashboard:PublicNodes:{agent}:Alias"] = "public-edge",
        ["Dashboard:PublicServices:shop:Node"] = "public-edge",
        ["Dashboard:PublicServices:shop:Kind"] = "docker-workload",
        ["Dashboard:PublicServices:shop:Source"] = "private-workload",
        ["Dashboard:PublicApplications:shop:Node"] = "public-edge",
        ["Dashboard:PublicApplications:shop:Source"] = "a-private-shop",
        ["Dashboard:PublicApplications:shop:Containers"] = "2",
        ["Dashboard:PublicReleases:site:Node"] = "public-edge",
        ["Dashboard:PublicReleases:site:Source"] = "r-private-site",
        ["Dashboard:PublicReleases:site:Detail"] = "releases",
        ["Dashboard:PublicReleases:pulse:Node"] = "public-edge",
        ["Dashboard:PublicReleases:pulse:Source"] = "r-private-pulse",
        ["Dashboard:PublicReleases:pulse:Detail"] = "all",
    };
}
