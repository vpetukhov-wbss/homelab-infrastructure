using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using Microsoft.Extensions.Time.Testing;
using Xunit;

namespace HomeLab.Pulse.Api.IntegrationTests;

public sealed class PipelinesTests : IDisposable
{
    private const string PathToPipelines = "/api/v1/pipelines.json";
    private static readonly DateTimeOffset Now = new(2026, 1, 27, 12, 0, 0, TimeSpan.Zero);
    private static readonly Guid Boot = new("a53130e9-aba0-4468-9320-34151e87a91b");
    private static readonly int[] Loads = [0, 0, 0];
    private readonly DirectoryInfo _temporary = Directory.CreateTempSubdirectory("pulse-pipelines-tests-");
    private string DatabasePath => Path.Combine(_temporary.FullName, "pulse.db");

    [Fact]
    public async Task EmptyCatalogPublishesNoPipelines()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock);
        using var client = app.CreateClient();
        var snapshot = await WaitAsync(client, _ => true);
        Assert.Empty(snapshot.GetProperty("pipelines").EnumerateArray());
    }

    [Fact]
    public async Task APipelineNobodyHasHeardOfYetIsUnknown()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        var snapshot = await WaitAsync(client, _ => true);

        // The pipelines come in the order of their public names.
        Assert.Equal(["pulse", "site"], snapshot.GetProperty("pipelines").EnumerateArray().Select(item => item.GetProperty("alias").GetString()));
        var pipeline = Pipeline(snapshot, "pulse");
        Assert.Equal("public-edge", pipeline.GetProperty("node").GetString());
        Assert.Equal("unknown", pipeline.GetProperty("status").GetString());
        foreach (var name in new[] { "observedAt", "state", "ci", "deploy" })
        {
            Assert.Equal(JsonValueKind.Null, pipeline.GetProperty(name).ValueKind);
        }
    }

    [Fact]
    public async Task ProjectsWhatARepositoryThatPublishesEverythingIsDoing()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);
        await PostAsync(client, Sample(Now, Now, Running(Now.AddSeconds(-50)), "live"));
        clock.Advance(TimeSpan.FromSeconds(2));
        var snapshot = await WaitAsync(client, root => Status(root, "pulse") == "available");

        var pipeline = Pipeline(snapshot, "pulse");
        Assert.Equal("running", pipeline.GetProperty("state").GetString());
        Assert.Equal(Now, pipeline.GetProperty("observedAt").GetDateTimeOffset());
        var ci = pipeline.GetProperty("ci");
        Assert.Equal(7, ci.GetProperty("windowDays").GetInt32());
        Assert.Equal(5, ci.GetProperty("runs").GetInt32());
        Assert.Equal(4, ci.GetProperty("succeeded").GetInt32());
        Assert.Equal(1, ci.GetProperty("failed").GetInt32());
        Assert.Equal(0, ci.GetProperty("cancelled").GetInt32());
        Assert.Equal(80, ci.GetProperty("successRate").GetDouble());
        Assert.Equal(95, ci.GetProperty("medianSeconds").GetInt32());
        Assert.Equal(130, ci.GetProperty("slowestSeconds").GetInt32());
        var recent = ci.GetProperty("recent");
        Assert.Equal(2, recent.GetArrayLength());
        Assert.Equal(["ci"], recent[0].GetProperty("workflows").EnumerateArray().Select(name => name.GetString()));
        Assert.Equal("1111111", recent[0].GetProperty("commit").GetString());
        Assert.Equal("success", recent[0].GetProperty("result").GetString());
        Assert.Equal(95, recent[0].GetProperty("seconds").GetInt32());
        Assert.Equal("failure", recent[1].GetProperty("result").GetString());

        var run = ci.GetProperty("active").EnumerateArray().Single();
        Assert.Equal("running", run.GetProperty("state").GetString());
        Assert.Equal(["private-flow", "second-flow"], run.GetProperty("workflows").EnumerateArray().Select(name => name.GetString()));
        Assert.Equal("4444444", run.GetProperty("commit").GetString());
        Assert.Equal(Now.AddSeconds(-50), run.GetProperty("startedAt").GetDateTimeOffset());
        Assert.Equal(2, run.GetProperty("jobsTotal").GetInt32());
        Assert.Equal(1, run.GetProperty("jobsDone").GetInt32());
        var test = run.GetProperty("jobs")[1];
        Assert.Equal("secret-test", test.GetProperty("name").GetString());
        Assert.Equal("Run suite", test.GetProperty("step").GetString());
        Assert.Equal(2, test.GetProperty("stepsDone").GetInt32());
        Assert.Equal(5, test.GetProperty("stepsTotal").GetInt32());

        var deploy = pipeline.GetProperty("deploy");
        Assert.Equal("live", deploy.GetProperty("state").GetString());
        Assert.Equal("aaaaaaa", deploy.GetProperty("commit").GetString());
        Assert.Equal(Now.AddHours(-1), deploy.GetProperty("releasedAt").GetDateTimeOffset());
        Assert.Equal(6, deploy.GetProperty("deploys").GetInt32());
        Assert.Equal(1, deploy.GetProperty("failedDeploys").GetInt32());
        Assert.Equal(75, deploy.GetProperty("medianSeconds").GetInt32());
        Assert.Equal(80, deploy.GetProperty("lastSeconds").GetInt32());
        Assert.Equal(JsonValueKind.Null, deploy.GetProperty("candidate").ValueKind);
        Assert.Equal(JsonValueKind.Null, deploy.GetProperty("attemptAt").ValueKind);

        foreach (var privateValue in new[] { "demo-a", "demo-b", "p-private", "r-private", "bootId", "sampleId" })
        {
            Assert.DoesNotContain(privateValue, snapshot.GetRawText(), StringComparison.Ordinal);
        }

        using var response = await client.GetAsync(PathToPipelines);
        Assert.True(response.Headers.CacheControl?.NoStore);
        using var saved = JsonDocument.Parse(await File.ReadAllTextAsync(DatabasePath + ".pipelines.json"));
        Assert.True(JsonElement.DeepEquals(snapshot.GetProperty("pipelines"), saved.RootElement.GetProperty("pipelines")));
    }

    [Fact]
    public async Task ARepositoryThatPublishesOnlyReleasesHidesFailuresNamesAndCandidates()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);
        await PostAsync(client, Sample(Now, Now, Running(Now.AddSeconds(-50)), "ci-failed", candidate: "5555555"));
        clock.Advance(TimeSpan.FromSeconds(2));
        var snapshot = await WaitAsync(client, root => Status(root, "site") == "available");

        var pipeline = Pipeline(snapshot, "site");
        // What a visitor sees: that something runs, and how the successful runs went.
        Assert.Equal("running", pipeline.GetProperty("state").GetString());
        var ci = pipeline.GetProperty("ci");
        Assert.Equal(4, ci.GetProperty("succeeded").GetInt32());
        Assert.Equal(95, ci.GetProperty("medianSeconds").GetInt32());
        foreach (var hidden in new[] { "runs", "failed", "cancelled", "successRate" })
        {
            Assert.Equal(JsonValueKind.Null, ci.GetProperty(hidden).ValueKind);
        }

        var recent = ci.GetProperty("recent").EnumerateArray().Single();
        Assert.Equal("success", recent.GetProperty("result").GetString());
        Assert.Equal(JsonValueKind.Null, recent.GetProperty("workflows").ValueKind);
        Assert.Equal(JsonValueKind.Null, recent.GetProperty("commit").ValueKind);
        var run = ci.GetProperty("active").EnumerateArray().Single();
        Assert.Equal("running", run.GetProperty("state").GetString());
        Assert.Equal(2, run.GetProperty("jobsTotal").GetInt32());
        Assert.Equal(1, run.GetProperty("jobsDone").GetInt32());
        foreach (var hidden in new[] { "workflows", "commit", "jobs" })
        {
            Assert.Equal(JsonValueKind.Null, run.GetProperty(hidden).ValueKind);
        }

        // The deploy shows what went live, and not that this commit did not.
        var deploy = pipeline.GetProperty("deploy");
        Assert.Equal(JsonValueKind.Null, deploy.GetProperty("state").ValueKind);
        Assert.Equal("aaaaaaa", deploy.GetProperty("commit").GetString());
        Assert.Equal(6, deploy.GetProperty("deploys").GetInt32());
        Assert.Equal(75, deploy.GetProperty("medianSeconds").GetInt32());
        foreach (var hidden in new[] { "candidate", "failedDeploys", "attemptAt" })
        {
            Assert.Equal(JsonValueKind.Null, deploy.GetProperty(hidden).ValueKind);
        }

        foreach (var secret in new[] { "secret-", "private-flow", "second-flow", "Run suite", "2222222", "4444444", "5555555", "failure", "ci-failed" })
        {
            Assert.DoesNotContain(secret, pipeline.GetRawText(), StringComparison.Ordinal);
        }
    }

    [Fact]
    public async Task TheHeadlineFollowsWhatIsGoingOnAndHidesWhatARepositoryKeepsToItself()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);

        async Task<JsonElement> ReportAsync(int minute, object? run, string state, DateTimeOffset? attemptAt = null)
        {
            var at = Now.AddMinutes(minute);
            clock.Advance(at - clock.GetUtcNow() + TimeSpan.FromSeconds(1));
            await PostAsync(client, Sample(at, at, run, state, attemptAt: attemptAt));
            clock.Advance(TimeSpan.FromSeconds(2));
            return await WaitAsync(client, root => ObservedAt(root, "pulse") == at);
        }

        var idle = await ReportAsync(0, null, "live");
        Assert.Equal("idle", Pipeline(idle, "pulse").GetProperty("state").GetString());
        Assert.Equal("idle", Pipeline(idle, "site").GetProperty("state").GetString());

        var queued = await ReportAsync(1, Running(Now.AddMinutes(1), state: "queued"), "live");
        Assert.Equal("queued", Pipeline(queued, "pulse").GetProperty("state").GetString());
        Assert.Equal("queued", Pipeline(queued, "site").GetProperty("state").GetString());

        var waiting = await ReportAsync(2, null, "waiting");
        Assert.Equal("waiting", Pipeline(waiting, "pulse").GetProperty("state").GetString());
        Assert.Equal("waiting", Pipeline(waiting, "pulse").GetProperty("deploy").GetProperty("state").GetString());
        Assert.Equal("idle", Pipeline(waiting, "site").GetProperty("state").GetString());
        Assert.Equal(JsonValueKind.Null, Pipeline(waiting, "site").GetProperty("deploy").GetProperty("state").ValueKind);

        var began = Now.AddMinutes(3).AddSeconds(-20);
        var deploying = await ReportAsync(3, null, "deploying", attemptAt: began);
        foreach (var alias in new[] { "pulse", "site" })
        {
            Assert.Equal("deploying", Pipeline(deploying, alias).GetProperty("state").GetString());
            var deploy = Pipeline(deploying, alias).GetProperty("deploy");
            Assert.Equal("deploying", deploy.GetProperty("state").GetString());
            Assert.Equal(began, deploy.GetProperty("attemptAt").GetDateTimeOffset());
        }

        // A deploy is announced once it has been started: a run going before it still comes first.
        var both = await ReportAsync(4, Running(Now.AddMinutes(4)), "deploying", attemptAt: began);
        Assert.Equal("running", Pipeline(both, "pulse").GetProperty("state").GetString());
    }

    [Fact]
    public async Task AReadingThatIsNotFreshShowsNothingLive()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);
        await PostAsync(client, Sample(Now, Now, Running(Now.AddSeconds(-50)), "live"));
        clock.Advance(TimeSpan.FromSeconds(2));
        await WaitAsync(client, root => Status(root, "pulse") == "available");

        clock.Advance(TimeSpan.FromSeconds(90));
        var stale = await WaitAsync(client, root => Status(root, "pulse") == "stale");
        var pipeline = Pipeline(stale, "pulse");
        Assert.Equal(Now, pipeline.GetProperty("observedAt").GetDateTimeOffset());
        foreach (var name in new[] { "state", "ci", "deploy" })
        {
            Assert.Equal(JsonValueKind.Null, pipeline.GetProperty(name).ValueKind);
        }

        // The producer says that GitHub could not be asked: no data, and no time of its own.
        var later = clock.GetUtcNow();
        var unavailable = new Dictionary<string, object> { ["status"] = "unavailable" };
        await PostAsync(client, Sample(later, later, ci: unavailable, release: unavailable));
        clock.Advance(TimeSpan.FromSeconds(2));
        var nothing = await WaitAsync(client, root => Status(root, "pulse") == "unavailable");
        Assert.Equal(JsonValueKind.Null, Pipeline(nothing, "pulse").GetProperty("observedAt").ValueKind);
        Assert.Equal(JsonValueKind.Null, Pipeline(nothing, "pulse").GetProperty("state").ValueKind);
        Assert.Equal(JsonValueKind.Null, Pipeline(nothing, "pulse").GetProperty("deploy").ValueKind);
    }

    [Fact]
    public async Task ADeployIsShownWhileGitHubCannotBeReached()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);
        var unavailable = new Dictionary<string, object> { ["status"] = "unavailable" };
        await PostAsync(client, Sample(Now, Now, ci: unavailable, state: "deploying", attemptAt: Now.AddSeconds(-30)));
        clock.Advance(TimeSpan.FromSeconds(2));
        var snapshot = await WaitAsync(client, root => Status(root, "pulse") == "unavailable");

        var pipeline = Pipeline(snapshot, "pulse");
        Assert.Equal("deploying", pipeline.GetProperty("state").GetString());
        Assert.Equal(JsonValueKind.Null, pipeline.GetProperty("ci").ValueKind);
        Assert.Equal(Now.AddSeconds(-30), pipeline.GetProperty("deploy").GetProperty("attemptAt").GetDateTimeOffset());
    }

    [Fact]
    public async Task AnUnreadableCiIsNotCalledIdleAndAnAnswerKeepsTheTimeOfItsContent()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);
        var unavailable = new Dictionary<string, object> { ["status"] = "unavailable" };
        await PostAsync(client, Sample(Now, Now, ci: unavailable, state: "live"));
        clock.Advance(TimeSpan.FromSeconds(2));
        var first = await WaitAsync(client, root => Status(root, "pulse") == "unavailable");

        var pipeline = Pipeline(first, "pulse");
        Assert.Equal(JsonValueKind.Null, pipeline.GetProperty("state").ValueKind);
        Assert.Equal("aaaaaaa", pipeline.GetProperty("deploy").GetProperty("commit").GetString());

        // What the browser orders by is when the content was made, not when it was asked for.
        clock.Advance(TimeSpan.FromSeconds(1));
        var again = await WaitAsync(client, _ => true);
        Assert.Equal(first.GetProperty("publishedAt").GetDateTimeOffset(), again.GetProperty("publishedAt").GetDateTimeOffset());
        Assert.True(again.GetProperty("generatedAt").GetDateTimeOffset() > first.GetProperty("generatedAt").GetDateTimeOffset());
    }

    [Fact]
    public async Task ADeployerThatRecordsNoDeploysIsNotSaidToHaveMadeNone()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);
        var older = Release(Now, "live", null, null);
        older.Remove("deploys");
        await PostAsync(client, Sample(Now, Now, release: older));
        clock.Advance(TimeSpan.FromSeconds(2));
        var snapshot = await WaitAsync(client, root => Status(root, "pulse") == "available");

        var deploy = Pipeline(snapshot, "pulse").GetProperty("deploy");
        Assert.Equal("aaaaaaa", deploy.GetProperty("commit").GetString());
        foreach (var unknown in new[] { "deploys", "failedDeploys", "medianSeconds", "lastSeconds" })
        {
            Assert.Equal(JsonValueKind.Null, deploy.GetProperty(unknown).ValueKind);
        }
    }

    [Fact]
    public async Task ASampleWithoutTheReadingsDoesNotEraseTheLastOnesWhileTheyAreFresh()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        await WaitAsync(client, _ => true);
        var earlier = Now.AddSeconds(-15);
        await PostAsync(client, Sample(earlier, earlier, Running(Now.AddSeconds(-50)), "live"));
        await PostAsync(client, Sample(Now, Now, withReadings: false));
        clock.Advance(TimeSpan.FromSeconds(2));
        var snapshot = await WaitAsync(client, root => Status(root, "pulse") == "available");

        Assert.Equal(earlier, Pipeline(snapshot, "pulse").GetProperty("observedAt").GetDateTimeOffset());
        Assert.Equal("running", Pipeline(snapshot, "pulse").GetProperty("state").GetString());
        Assert.Equal("live", Pipeline(snapshot, "pulse").GetProperty("deploy").GetProperty("state").GetString());
    }

    [Fact]
    public async Task ChangesArePushedToBrowsersAndEveryAnswerCarriesItsOwnTime()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        app.UseKestrel(0);
        using var client = app.CreateClient();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        var cancellationToken = deadline.Token;
        await WaitAsync(client, _ => true);
        await using var events = new PulseEvents(client.BaseAddress!);
        await events.ConnectAsync(cancellationToken);

        await PostAsync(client, Sample(Now, Now, Running(Now.AddSeconds(-50)), "live"));
        clock.Advance(TimeSpan.FromSeconds(2));
        var running = await events.ReadPipelinesAsync(root => State(root, "pulse") == "running", cancellationToken);
        Assert.Equal(1, running.GetProperty("schemaVersion").GetInt32());
        Assert.Equal(clock.GetUtcNow(), running.GetProperty("generatedAt").GetDateTimeOffset());
        Assert.DoesNotContain("p-private", running.GetRawText(), StringComparison.Ordinal);

        // What a browser that fetches it later is told is the same, made at the time it asks.
        clock.Advance(TimeSpan.FromSeconds(7));
        var fetched = await WaitAsync(client, root => State(root, "pulse") == "running");
        Assert.True(JsonElement.DeepEquals(running.GetProperty("pipelines"), fetched.GetProperty("pipelines")));
        Assert.Equal(clock.GetUtcNow(), fetched.GetProperty("generatedAt").GetDateTimeOffset());

        var at = Now.AddSeconds(15);
        clock.Advance(at - clock.GetUtcNow() + TimeSpan.FromSeconds(1));
        await PostAsync(client, Sample(at, at, null, "live"));
        clock.Advance(TimeSpan.FromSeconds(2));
        var idle = await events.ReadPipelinesAsync(root => State(root, "pulse") == "idle", cancellationToken);
        Assert.Equal(at, Pipeline(idle, "pulse").GetProperty("observedAt").GetDateTimeOffset());

        // The producer goes quiet: the browsers are told that what they hold is no longer current.
        clock.Advance(TimeSpan.FromSeconds(120));
        var stale = await events.ReadPipelinesAsync(root => Status(root, "pulse") == "stale", cancellationToken);
        Assert.Equal(JsonValueKind.Null, Pipeline(stale, "pulse").GetProperty("state").ValueKind);
    }

    [Fact]
    public async Task TheProductionCollectorsReportAPipelineTheReceiverAccepts()
    {
        var catalog = Catalog("demo-a");
        await using var app = new PulseApiFactory(DatabasePath, dashboard: catalog);
        app.UseKestrel(0);
        using var client = app.CreateClient();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(30));
        var fixtures = Path.Combine(_temporary.FullName, "agent-files");
        await PythonAgentFixture.SendAsync(client.BaseAddress!, deadline.Token, applicationsDirectory: fixtures);

        var snapshot = await WaitAsync(client, root => Status(root, "pulse") == "available");
        var pipeline = Pipeline(snapshot, "pulse");
        Assert.Equal("running", pipeline.GetProperty("state").GetString());
        Assert.Equal(4, pipeline.GetProperty("ci").GetProperty("succeeded").GetInt32());
        var run = pipeline.GetProperty("ci").GetProperty("active").EnumerateArray().Single();
        Assert.Equal("Run tests", run.GetProperty("jobs")[0].GetProperty("step").GetString());
        var deploy = pipeline.GetProperty("deploy");
        Assert.Equal("live", deploy.GetProperty("state").GetString());
        Assert.Equal("bbbbbbb", deploy.GetProperty("commit").GetString());
        Assert.Equal(1, deploy.GetProperty("deploys").GetInt32());
        Assert.Equal(1, deploy.GetProperty("failedDeploys").GetInt32());
        Assert.Equal(80, deploy.GetProperty("medianSeconds").GetInt32());
        Assert.Equal("unknown", Status(snapshot, "site"));
    }

    [Theory]
    [InlineData("Dashboard:PublicPipelines:site:Detail", "some")]
    [InlineData("Dashboard:PublicPipelines:site:Detail", null)]
    [InlineData("Dashboard:PublicPipelines:site:Source", null)]
    [InlineData("Dashboard:PublicPipelines:site:Source", "Not An Alias")]
    [InlineData("Dashboard:PublicPipelines:site:Release", "Not An Alias")]
    [InlineData("Dashboard:PublicPipelines:site:Node", "elsewhere")]
    [InlineData("Dashboard:PublicPipelines:site:Node", null)]
    [InlineData("Dashboard:PublicPipelines:pulse:Source", "p-private-site")]
    [InlineData("Dashboard:PublicPipelines:Not An Alias:Node", "public-edge")]
    public async Task InvalidPipelineEntriesFailStartup(string key, string? value)
    {
        var catalog = Catalog();
        catalog[key] = value;
        await using var app = new PulseApiFactory(DatabasePath, dashboard: catalog);
        var error = Assert.Throws<InvalidOperationException>(() => app.CreateClient());
        Assert.StartsWith("Dashboard pipelines require", error.Message, StringComparison.Ordinal);
    }

    // Otherwise a visitor would read a name that is meant to stay private: an agent's or a collector's.
    [Theory]
    [InlineData("demo-a")]
    [InlineData("p-private-site")]
    [InlineData("r-private-pulse")]
    [InlineData("private-workload")]
    public async Task APublicNameMayNotBeAPrivateOne(string name)
    {
        var catalog = Catalog();
        catalog["Dashboard:PublicServices:shop:Node"] = "public-edge";
        catalog["Dashboard:PublicServices:shop:Kind"] = "docker-workload";
        catalog["Dashboard:PublicServices:shop:Source"] = "private-workload";
        catalog[$"Dashboard:PublicPipelines:{name}:Node"] = "public-edge";
        catalog[$"Dashboard:PublicPipelines:{name}:Source"] = "p-fresh";
        catalog[$"Dashboard:PublicPipelines:{name}:Detail"] = "all";
        await using var app = new PulseApiFactory(DatabasePath, dashboard: catalog);
        var error = Assert.Throws<InvalidOperationException>(() => app.CreateClient());
        Assert.StartsWith("Dashboard pipelines require", error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public async Task APipelineWithNothingPrivateInItsNameStarts()
    {
        var catalog = Catalog();
        catalog["Dashboard:PublicPipelines:fresh:Node"] = "public-edge";
        catalog["Dashboard:PublicPipelines:fresh:Source"] = "p-fresh";
        catalog["Dashboard:PublicPipelines:fresh:Detail"] = "all";
        await using var app = new PulseApiFactory(DatabasePath, dashboard: catalog);
        using var client = app.CreateClient();
        Assert.Equal(["fresh", "pulse", "site"], (await WaitAsync(client, _ => true)).GetProperty("pipelines")
            .EnumerateArray().Select(item => item.GetProperty("alias").GetString()));
    }

    [Fact]
    public async Task MoreThanSixteenPipelinesFailStartup()
    {
        var catalog = Catalog();
        foreach (var index in Enumerable.Range(0, 15))
        {
            catalog[$"Dashboard:PublicPipelines:extra-{index}:Node"] = "public-edge";
            catalog[$"Dashboard:PublicPipelines:extra-{index}:Source"] = $"p-extra-{index}";
            catalog[$"Dashboard:PublicPipelines:extra-{index}:Detail"] = "all";
        }

        await using var app = new PulseApiFactory(DatabasePath, dashboard: catalog);
        var error = Assert.Throws<InvalidOperationException>(() => app.CreateClient());
        Assert.StartsWith("Dashboard pipelines require", error.Message, StringComparison.Ordinal);
    }

    public void Dispose() => _temporary.Delete(recursive: true);

    private static Dictionary<string, string?> Catalog(string agent = "demo-a") => new(StringComparer.Ordinal)
    {
        [$"Dashboard:PublicNodes:{agent}:Alias"] = "public-edge",
        ["Dashboard:PublicPipelines:site:Node"] = "public-edge",
        ["Dashboard:PublicPipelines:site:Source"] = "p-private-site",
        ["Dashboard:PublicPipelines:site:Release"] = "r-private-site",
        ["Dashboard:PublicPipelines:site:Detail"] = "releases",
        ["Dashboard:PublicPipelines:pulse:Node"] = "public-edge",
        ["Dashboard:PublicPipelines:pulse:Source"] = "p-private-pulse",
        ["Dashboard:PublicPipelines:pulse:Release"] = "r-private-pulse",
        ["Dashboard:PublicPipelines:pulse:Detail"] = "all",
    };

    private static JsonElement Pipeline(JsonElement root, string alias) =>
        root.GetProperty("pipelines").EnumerateArray().Single(item => item.GetProperty("alias").GetString() == alias);

    private static string? Status(JsonElement root, string alias) => Pipeline(root, alias).GetProperty("status").GetString();

    private static string? State(JsonElement root, string alias) => Pipeline(root, alias).GetProperty("state").GetString();

    private static DateTimeOffset? ObservedAt(JsonElement root, string alias)
    {
        var value = Pipeline(root, alias).GetProperty("observedAt");
        return value.ValueKind == JsonValueKind.String ? value.GetDateTimeOffset() : null;
    }

    // Seven days of runs: four that succeeded and one that failed; what is going now, if anything, comes with the call.
    private static Dictionary<string, object> Ci(DateTimeOffset at, object? active) => new(StringComparer.Ordinal)
    {
        ["status"] = "available",
        ["observedAt"] = at.UtcDateTime,
        ["windowDays"] = 7,
        ["runs"] = 5,
        ["succeeded"] = 4,
        ["failed"] = 1,
        ["cancelled"] = 0,
        ["medianSeconds"] = 95,
        ["slowestSeconds"] = 130,
        ["recent"] = new object[]
        {
            new { workflows = new[] { "ci" }, commit = "1111111", result = "success", startedAt = at.AddMinutes(-30).UtcDateTime, seconds = 95 },
            new { workflows = new[] { "ci" }, commit = "2222222", result = "failure", startedAt = at.AddHours(-2).UtcDateTime, seconds = 40 },
        },
        ["active"] = active is null ? Array.Empty<object>() : new[] { active },
    };

    private static object Running(DateTimeOffset startedAt, string state = "running") => new
    {
        workflows = new[] { "private-flow", "second-flow" },
        commit = "4444444",
        state,
        startedAt = startedAt.UtcDateTime,
        jobs = new object[]
        {
            new { name = "secret-build", state = "success", startedAt = startedAt.UtcDateTime },
            new { name = "secret-test", state = "running", startedAt = startedAt.AddSeconds(20).UtcDateTime, step = "Run suite", stepsDone = 2, stepsTotal = 5 },
        },
    };

    // The deployer's side: aaaaaaa went live an hour ago, and of the last week's deploys one failed.
    private static Dictionary<string, object> Release(DateTimeOffset at, string state, string? candidate, DateTimeOffset? attemptAt)
    {
        var reading = new Dictionary<string, object>(StringComparer.Ordinal)
        {
            ["status"] = "available",
            ["observedAt"] = at.UtcDateTime,
            ["commit"] = "aaaaaaa",
            ["releasedAt"] = at.AddHours(-1).UtcDateTime,
            ["checkedAt"] = at.AddMinutes(-2).UtcDateTime,
            ["state"] = state,
            ["events"] = new object[]
            {
                new { at = at.AddMinutes(-5).UtcDateTime, @event = "ci-failed", commit = "2222222" },
                new { at = at.AddHours(-1).UtcDateTime, @event = "deployed", commit = "aaaaaaa" },
            },
            ["deploys"] = new { count = 6, failed = 1, medianSeconds = 75, lastSeconds = 80 },
        };
        if (candidate is not null)
        {
            reading["candidate"] = candidate;
        }

        if (attemptAt is { } began)
        {
            reading["attemptAt"] = began.UtcDateTime;
        }

        return reading;
    }

    // Both pipelines get the same readings; state and candidate are the deployer's, run is what CI is doing.
    private static string Sample(
        DateTimeOffset envelope, DateTimeOffset observed, object? run = null, string state = "live", string? candidate = null,
        DateTimeOffset? attemptAt = null, Dictionary<string, object>? ci = null, Dictionary<string, object>? release = null,
        bool withReadings = true)
    {
        var values = new Dictionary<string, object>(StringComparer.Ordinal)
        {
            ["bootId"] = Boot,
            ["cpuTimesSeconds"] = new { user = 0, nice = 0, system = 0, idle = 0, iowait = 0, irq = 0, softirq = 0, steal = 0 },
            ["memory"] = new { totalBytes = 1000, availableBytes = 250, swapTotalBytes = 0, swapFreeBytes = 0 },
            ["loadAverage"] = Loads,
            ["uptimeSeconds"] = 100,
            ["filesystems"] = new { },
            ["network"] = new { },
            ["temperaturesCelsius"] = new { },
        };
        if (withReadings)
        {
            var reading = ci ?? Ci(observed, run);
            var deploy = release ?? Release(observed, state, candidate, attemptAt);
            values["pipelines"] = new Dictionary<string, object>(StringComparer.Ordinal)
            {
                ["p-private-pulse"] = reading,
                ["p-private-site"] = reading,
            };
            values["releases"] = new Dictionary<string, object>(StringComparer.Ordinal)
            {
                ["r-private-pulse"] = deploy,
                ["r-private-site"] = deploy,
            };
        }

        return JsonSerializer.Serialize(new
        {
            schemaVersion = 1,
            sampleId = Guid.NewGuid(),
            observedAt = envelope.UtcDateTime,
            kind = "host",
            values,
        }, JsonSerializerOptions.Web);
    }

    private static async Task<JsonElement> WaitAsync(HttpClient client, Func<JsonElement, bool> condition)
    {
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        while (true)
        {
            using var response = await client.GetAsync(PathToPipelines, timeout.Token);
            if (response.StatusCode != HttpStatusCode.ServiceUnavailable)
            {
                response.EnsureSuccessStatusCode();
                using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync(timeout.Token));
                if (condition(json.RootElement))
                {
                    Assert.Equal(1, json.RootElement.GetProperty("schemaVersion").GetInt32());
                    Assert.Equal(TimeSpan.Zero, json.RootElement.GetProperty("generatedAt").GetDateTimeOffset().Offset);
                    return json.RootElement.Clone();
                }
            }

            await Task.Delay(TimeSpan.FromMilliseconds(20), timeout.Token);
        }
    }

    private static async Task PostAsync(HttpClient client, string sample)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, "/internal/v1/telemetry");
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", PulseApiFactory.AgentToken);
        request.Content = new StringContent(sample, Encoding.UTF8, "application/json");
        using var response = await client.SendAsync(request);
        Assert.Equal(HttpStatusCode.NoContent, response.StatusCode);
    }
}
