using System.Net;
using System.Net.Http.Headers;
using System.Text;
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

// The edge's count of the requests to the sites: what the owner is told, what a stranger is, and that a count which
// comes again and again, late or not at all, is neither counted twice nor read as nobody coming.
public sealed class SiteVisitsTests : IDisposable
{
    private static readonly DateTimeOffset Now = new(2026, 12, 21, 12, 0, 0, TimeSpan.Zero);
    private static readonly TimeSpan Look = TimeSpan.FromSeconds(2);
    private readonly DirectoryInfo _temporary = Directory.CreateTempSubdirectory("pulse-visits-tests-");
    private string DatabasePath => Path.Combine(_temporary.FullName, "pulse.db");

    [Fact]
    public async Task TheOwnerSeesHowEachCountedSiteWasAskedFor()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await CountAsync(client);
        clock.Advance(Look);

        var snapshot = await WaitAsync(client, Owner, IsCounted);
        Assert.Equal(Now, snapshot.GetProperty("countedAt").GetDateTimeOffset());
        var shop = Site(snapshot, "shop").GetProperty("traffic");
        Assert.Equal("""{"answered":6,"moved":1,"missing":2,"failed":1}""", shop.GetProperty("lastHour").GetRawText());
        Assert.Equal("""{"people":3,"bots":1,"own":1}""", shop.GetProperty("lastDay").GetRawText());
        var recent = shop.GetProperty("recent").EnumerateArray().ToArray();
        Assert.Equal(
            """{"at":"2026-12-21T11:59:30.25+00:00","result":"answered","milliseconds":12.5,"from":"person","visit":true,"country":"BG"}""",
            recent[0].GetRawText());
        Assert.Equal(JsonValueKind.Null, recent[1].GetProperty("milliseconds").ValueKind);
        // A program's request has its country too, for the globe; it is no visit of a person.
        Assert.Equal(("bot", false, "US"), (recent[1].GetProperty("from").GetString(), recent[1].GetProperty("visit").GetBoolean(), recent[1].GetProperty("country").GetString()));
        // A site that is counted and that nobody asked for: nobody, not nothing known.
        Assert.Equal("""{"answered":0,"moved":0,"missing":0,"failed":0}""", Site(snapshot, "firm").GetProperty("traffic").GetProperty("lastHour").GetRawText());
        Assert.Equal(3, Site(snapshot, "safe").GetProperty("traffic").GetProperty("lastHour").GetProperty("answered").GetInt32());

        var (_, detail) = await GetAsync(client, "/api/v1/sites/shop.json", Owner);
        var visits = detail.GetProperty("visits");
        Assert.Equal("2026-12-21", visits.GetProperty("countingSince").GetString());
        Assert.Equal("""[{"country":"BG","people":2},{"country":"DE","people":1}]""", visits.GetProperty("countries").GetRawText());
        Assert.Equal("""[{"country":"BG","lastDay":"2026-12-21"},{"country":"DE","lastDay":"2026-12-21"}]""", visits.GetProperty("seen").GetRawText());
        Assert.Equal("""{"requests":9,"at":"2026-12-21T11:58:00+00:00"}""", visits.GetProperty("busiest").GetRawText());
        Assert.Equal("BG", visits.GetProperty("home").GetString());
        // Four weeks of hours, the last one still going on; the hours in which nothing was counted are not known.
        Assert.Equal(Now.AddHours(-671), visits.GetProperty("hoursFrom").GetDateTimeOffset());
        var hours = visits.GetProperty("hours").EnumerateArray().ToArray();
        Assert.Equal(672, hours.Length);
        Assert.Equal((3, 0), (hours[670].GetInt32(), hours[671].GetInt32()));
        Assert.All(hours[..670], hour => Assert.Equal(JsonValueKind.Null, hour.ValueKind));

        var (_, hour) = await GetAsync(client, "/api/v1/sites/shop/1h.json", Owner);
        var buckets = hour.GetProperty("buckets").EnumerateArray().Select(bucket => bucket.GetProperty("requests")).ToArray();
        Assert.Equal("""{"answered":5,"moved":1,"missing":2,"failed":1}""", buckets[57].GetRawText());
        Assert.Equal(JsonValueKind.Null, buckets[58].ValueKind);
        Assert.Equal("""{"answered":1,"moved":0,"missing":0,"failed":0}""", buckets[59].GetRawText());
        var (_, day) = await GetAsync(client, "/api/v1/sites/firm/24h.json", Owner);
        Assert.Equal("""{"answered":0,"moved":0,"missing":0,"failed":0}""", day.GetProperty("buckets")[95].GetProperty("requests").GetRawText());
        Assert.Equal(JsonValueKind.Null, day.GetProperty("buckets")[94].GetProperty("requests").ValueKind);
    }

    [Fact]
    public async Task AStrangerIsToldWhoAskedForTheOpenSitesOnly()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        app.UseKestrel(0);
        using var client = app.CreateClient();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        await using var live = new PulseEvents(client.BaseAddress!, new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["X-Forwarded-For"] = Stranger,
        });
        await live.ConnectAsync(deadline.Token);
        await CountAsync(client);
        clock.Advance(Look);

        var told = await live.ReadSitesAsync(IsCounted, deadline.Token);
        var snapshot = await WaitAsync(client, Stranger, IsCounted);
        foreach (var list in new[] { told, snapshot })
        {
            Assert.Equal(["shop", "firm"], Aliases(list));
            Assert.Equal(6, Site(list, "shop").GetProperty("traffic").GetProperty("lastHour").GetProperty("answered").GetInt32());
            Assert.Equal(JsonValueKind.Null, Site(list, "firm").GetProperty("traffic").ValueKind);
        }

        var (_, shop) = await GetAsync(client, "/api/v1/sites/shop.json", Stranger);
        Assert.Equal(2, shop.GetProperty("visits").GetProperty("countries").GetArrayLength());
        var (_, firm) = await GetAsync(client, "/api/v1/sites/firm.json", Stranger);
        Assert.Equal(JsonValueKind.Null, firm.GetProperty("visits").ValueKind);
        var (_, firmHour) = await GetAsync(client, "/api/v1/sites/firm/1h.json", Stranger);
        Assert.All(firmHour.GetProperty("buckets").EnumerateArray(), bucket => Assert.Equal(JsonValueKind.Null, bucket.GetProperty("requests").ValueKind));
        // The owner is told the firm's, from the same answer that was kept a moment ago.
        var (_, ownersHour) = await GetAsync(client, "/api/v1/sites/firm/1h.json", Owner);
        Assert.Equal(JsonValueKind.Object, ownersHour.GetProperty("buckets")[59].GetProperty("requests").ValueKind);
        foreach (var answer in new[] { told, snapshot, shop, firm, firmHour })
        {
            Assert.DoesNotContain("safe", answer.GetRawText(), StringComparison.Ordinal);
        }
    }

    // The counter sends a minute again until it is through, every time with all of it so far, and the agent sends what
    // waited in its outbox after what is new.
    [Fact]
    public async Task EachCountComesManyTimesAndOnlyTheLargestIsTrue()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        var minute = Now.AddMinutes(-3);
        JsonObject[] parcels =
        [
            Counted(minutes: [Minute(minute, answered: 1, people: 1)], days: [Day(Now, ("BG", 1))]),
            Counted(minutes: [Minute(minute, answered: 4, missing: 1, people: 2, bots: 1)], days: [Day(Now, ("BG", 2), ("FR", 1))]),
            // An older count, late.
            Counted(minutes: [Minute(minute, answered: 2, people: 1)], days: [Day(Now, ("BG", 1))]),
            // As busy as the first minute: the first stays the busiest. Twice in one sample.
            Counted(minutes: [Minute(minute.AddMinutes(1), answered: 2), Minute(minute.AddMinutes(1), answered: 4, missing: 1)]),
        ];
        foreach (var parcel in parcels)
        {
            await PostAsync(client, Sample(Now, visits: new JsonObject { ["shop"] = parcel }), fromEdge: true);
        }

        await using var scope = app.Services.CreateAsyncScope();
        var database = scope.ServiceProvider.GetRequiredService<TelemetryDbContext>();
        var minutes = await database.SiteTraffic.AsNoTracking().OrderBy(item => item.Minute).ToListAsync();
        Assert.Equal(
            [(minute.ToUnixTimeSeconds(), 4, 1, 2, 1), (minute.AddMinutes(1).ToUnixTimeSeconds(), 4, 1, 0, 0)],
            minutes.Select(item => (item.Minute, item.Answered, item.Missing, item.People, item.Bots)));
        var day = Assert.Single(await database.SiteTrafficDays.AsNoTracking().ToListAsync());
        Assert.Equal((10, 2, 1, 0, 5, minute.ToUnixTimeSeconds()), (day.Requests, day.People, day.Bots, day.Own, day.BusiestRequests, day.BusiestMinute));
        var countries = await database.SiteVisitCountries.AsNoTracking().OrderBy(item => item.Country).ToListAsync();
        Assert.Equal([("BG", 2), ("FR", 1)], countries.Select(item => (item.Country, item.People)));
        Assert.Equal([Now.ToUnixTimeSeconds()], await database.SiteCountedMinutes.AsNoTracking().Select(item => item.Minute).ToListAsync());

        // The requests of the last minute are sent each time, too, and are listed once.
        await PostAsync(client, Sample(Now, visits: new JsonObject { ["shop"] = Counted(requests: [Request(Now.AddSeconds(-5))]) }), fromEdge: true);
        await PostAsync(client, Sample(Now, visits: new JsonObject
        {
            ["shop"] = Counted(requests: [Request(Now.AddSeconds(-5)), Request(Now.AddSeconds(-1), "failed")]),
        }), fromEdge: true);
        var readings = app.Services.GetRequiredService<SiteReadings>();
        Assert.Equal(["answered", "failed"], readings.Requests("shop", Now.AddMinutes(-5)).Select(request => request.Result));
    }

    [Fact]
    public async Task OnlyTheEdgesCountOfTheCountedSitesIsBelieved()
    {
        var catalog = Catalog();
        catalog.Remove("Dashboard:Sites:1:Visits");
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: catalog);
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        var counted = new JsonObject
        {
            ["shop"] = Counted(minutes: [Minute(Now, answered: 1)]),
            ["firm"] = Counted(minutes: [Minute(Now, answered: 2)], days: [Day(Now, ("BG", 1))]),
            ["unlisted"] = Counted(minutes: [Minute(Now, answered: 3)]),
        };
        // From the machine that checks the sites, not the one they are asked for at.
        await PostAsync(client, Sample(Now, visits: counted));
        await using var scope = peered.Services.CreateAsyncScope();
        var database = scope.ServiceProvider.GetRequiredService<TelemetryDbContext>();
        Assert.Empty(await database.SiteTraffic.ToListAsync());
        Assert.Empty(await database.SiteCountedMinutes.ToListAsync());
        Assert.Null(peered.Services.GetRequiredService<SiteReadings>().CountedAt);

        // Minutes from further back than samples are taken from, and further ahead than the receiver's clock allows.
        counted["shop"]!["minutes"]!.AsArray().Add(Minute(Now.AddDays(-8)));
        counted["shop"]!["minutes"]!.AsArray().Add(Minute(Now.AddMinutes(6)));
        await PostAsync(client, Sample(Now, visits: counted), fromEdge: true);
        var stored = Assert.Single(await database.SiteTraffic.AsNoTracking().ToListAsync());
        Assert.Equal(("shop", Now.ToUnixTimeSeconds()), (stored.Site, stored.Minute));
        Assert.Empty(await database.SiteVisitCountries.ToListAsync());

        clock.Advance(Look);
        var snapshot = await WaitAsync(client, Owner, root => Site(root, "shop").GetProperty("traffic").ValueKind == JsonValueKind.Object);
        Assert.Equal(JsonValueKind.Null, Site(snapshot, "firm").GetProperty("traffic").ValueKind);
        var (_, detail) = await GetAsync(client, "/api/v1/sites/firm.json", Owner);
        Assert.Equal(JsonValueKind.Null, detail.GetProperty("visits").ValueKind);
        var (_, hour) = await GetAsync(client, "/api/v1/sites/firm/1h.json", Owner);
        Assert.All(hour.GetProperty("buckets").EnumerateArray(), bucket => Assert.Equal(JsonValueKind.Null, bucket.GetProperty("requests").ValueKind));
        Assert.DoesNotContain("unlisted", snapshot.GetRawText(), StringComparison.Ordinal);
    }

    [Fact]
    public async Task WhenTheCountStopsNothingIsShownInItsPlace()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        await CountAsync(client);
        clock.Advance(Look);
        await WaitAsync(client, Owner, IsCounted);

        clock.Advance(TimeSpan.FromSeconds(90));
        var stopped = await WaitAsync(client, Owner, root => root.GetProperty("countedAt").ValueKind == JsonValueKind.Null);
        Assert.All(stopped.GetProperty("sites").EnumerateArray(), site => Assert.Equal(JsonValueKind.Null, site.GetProperty("traffic").ValueKind));
        // What was counted stays; the minutes after it are not known.
        var (_, hour) = await GetAsync(client, "/api/v1/sites/shop/1h.json", Owner);
        var buckets = hour.GetProperty("buckets").EnumerateArray().Select(bucket => bucket.GetProperty("requests")).ToArray();
        Assert.Equal(1, buckets[58].GetProperty("answered").GetInt32());
        Assert.Equal(JsonValueKind.Null, buckets[59].ValueKind);
    }

    // A stranger on the live connection sees when the list is sent. Every count makes it again, whether of an open
    // site, of a private one or of none.
    [Fact]
    public async Task WhenTheListIsMadeAgainDoesNotTellWhoAskedForAPrivateSite()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, dashboard: Catalog());
        using var client = app.CreateClient();
        var readings = app.Services.GetRequiredService<SiteReadings>();
        foreach (var counted in new[]
        {
            new JsonObject(),
            new JsonObject { ["safe"] = Counted(minutes: [Minute(Now, own: 1, answered: 1)]) },
            new JsonObject { ["shop"] = Counted(minutes: [Minute(Now, people: 1, answered: 1)]) },
        })
        {
            var before = readings.Revision;
            await PostAsync(client, Sample(Now, visits: counted), fromEdge: true);
            Assert.Equal(before + 1, readings.Revision);
        }

        // A reading that is not available says nothing of anybody, and is not a count.
        var quiet = readings.Revision;
        var unavailable = Sample(Now).Replace("\"bootId\"", "\"visits\":{\"status\":\"unavailable\"},\"bootId\"", StringComparison.Ordinal);
        await PostAsync(client, unavailable, fromEdge: true);
        Assert.Equal(quiet, readings.Revision);
        Assert.Equal(Now, readings.CountedAt);
    }

    [Fact]
    public async Task TheVisitsAreNotKeptInTheRawSample()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now), dashboard: Catalog());
        using var client = app.CreateClient();
        await CountAsync(client);
        await using var scope = app.Services.CreateAsyncScope();
        var database = scope.ServiceProvider.GetRequiredService<TelemetryDbContext>();
        var payload = Assert.Single(await database.Samples.AsNoTracking().Select(sample => sample.Payload).ToListAsync());
        var values = JsonDocument.Parse(payload).RootElement.GetProperty("values");
        Assert.False(values.TryGetProperty("visits", out _));
        Assert.Equal(42, values.GetProperty("uptimeSeconds").GetInt32());
    }

    [Theory]
    // The lab's own request has no country; a count is never negative; a minute begins on the minute.
    [InlineData("""{"requests":[{"at":"2026-12-21T11:59:59.000Z","result":"answered","from":"own","visit":false,"country":"BG"}]}""")]
    [InlineData("""{"requests":[{"at":"2026-12-21T11:59:59.000Z","result":"answered","from":"person","visit":false,"country":"bg"}]}""")]
    [InlineData("""{"requests":[{"at":"2026-12-21T11:59:59.000Z","result":"teapot","from":"person","visit":false}]}""")]
    [InlineData("""{"requests":[{"at":"2026-12-21T11:59:59.000Z","result":"answered","from":"person","visit":false,"url":"/secret"}]}""")]
    [InlineData("""{"minutes":[{"at":"2026-12-21T11:59:30Z","answered":1,"moved":0,"missing":0,"failed":0,"people":0,"bots":0,"own":0}]}""")]
    [InlineData("""{"minutes":[{"at":"2026-12-21T11:59:00Z","answered":-1,"moved":0,"missing":0,"failed":0,"people":0,"bots":0,"own":0}]}""")]
    [InlineData("""{"minutes":[{"at":"2026-12-21T11:59:00Z","answered":1,"moved":0,"missing":0,"failed":0,"people":0,"bots":0,"own":0,"address":"198.51.100.0"}]}""")]
    [InlineData("""{"days":[{"date":"2026-12-21","countries":{"bg":1}}]}""")]
    [InlineData("""{"days":[{"date":"2026-13-45","countries":{"BG":1}}]}""")]
    [InlineData("""{}""")]
    public async Task ACountOfAnotherShapeIsRefused(string site)
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now), dashboard: Catalog());
        using var client = app.CreateClient();
        var sample = Sample(Now, visits: new JsonObject { ["shop"] = JsonNode.Parse(site)!.AsObject() });
        using var request = new HttpRequestMessage(HttpMethod.Post, "/internal/v1/telemetry")
        {
            Content = new StringContent(sample, Encoding.UTF8, "application/json"),
        };
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", PulseApiFactory.OtherAgentToken);
        using var response = await client.SendAsync(request);
        Assert.Equal(HttpStatusCode.UnprocessableEntity, response.StatusCode);
    }

    [Fact]
    public async Task OldMinutesGoAndTheDaysAndCountriesStay()
    {
        var clock = new FakeTimeProvider(Now);
        await using var app = new PulseApiFactory(DatabasePath, clock: clock, runRetentionWorker: false, dashboard: Catalog());
        await using var scope = app.Services.CreateAsyncScope();
        var database = scope.ServiceProvider.GetRequiredService<TelemetryDbContext>();
        var today = SiteDay.Of(Now.ToUnixTimeSeconds());
        foreach (var days in new[] { 36, 34 })
        {
            var minute = Now.AddDays(-days).ToUnixTimeSeconds();
            database.SiteTraffic.Add(new SiteTraffic { Site = "shop", Minute = minute, Answered = 1 });
            database.SiteCountedMinutes.Add(new SiteCountedMinute { Minute = minute });
        }

        foreach (var day in new[] { today - 401, today - 399, today - 36 })
        {
            database.SiteTrafficDays.Add(new SiteTrafficDay { Site = "shop", Day = day, Requests = 1 });
            database.SiteVisitCountries.Add(new SiteVisitCountry { Site = "shop", Day = day, Country = "BG", People = 1 });
        }

        await database.SaveChangesAsync();
        await scope.ServiceProvider.GetRequiredService<SiteRetention>().RunAsync(CancellationToken.None);
        var kept = Now.AddDays(-34).ToUnixTimeSeconds();
        Assert.Equal([kept], await database.SiteTraffic.AsNoTracking().Select(item => item.Minute).ToListAsync());
        Assert.Equal([kept], await database.SiteCountedMinutes.AsNoTracking().Select(item => item.Minute).ToListAsync());
        Assert.Equal([today - 399, today - 36], await database.SiteTrafficDays.AsNoTracking().OrderBy(day => day.Day).Select(day => day.Day).ToListAsync());
        Assert.Equal([today - 399, today - 36], await database.SiteVisitCountries.AsNoTracking().OrderBy(day => day.Day).Select(day => day.Day).ToListAsync());
    }

    public void Dispose() => _temporary.Delete(recursive: true);

    private static bool IsCounted(JsonElement root) => Site(root, "shop").GetProperty("traffic").ValueKind == JsonValueKind.Object;

    // Two minutes of the open shop, of which the earlier was the busier; its countries today; two requests of the
    // last minute. Three requests to the private site; nobody at the firm's.
    private static Task CountAsync(HttpClient client) => PostAsync(client, Sample(Now, visits: new JsonObject
    {
        ["shop"] = Counted(
            minutes:
            [
                Minute(Now.AddMinutes(-2), answered: 5, moved: 1, missing: 2, failed: 1, people: 3, bots: 1, own: 1),
                Minute(Now, answered: 1),
            ],
            days: [Day(Now, ("DE", 1), ("BG", 2))],
            requests:
            [
                Request(Now.AddSeconds(-29.75), visit: true, country: "BG"),
                Request(Now.AddSeconds(-10), "missing", "bot", ms: null, country: "US"),
            ]),
        ["safe"] = Counted(minutes: [Minute(Now, answered: 3, own: 1)]),
    }), fromEdge: true);
}
