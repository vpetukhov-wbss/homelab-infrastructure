using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Xunit;

namespace HomeLab.Pulse.Api.IntegrationTests;

// The catalog of the site tests and the samples an agent would send about it.
internal static class SiteSamples
{
    public const string Stranger = "198.51.100.7";
    public const string Owner = "10.44.1.5";
    public const string OwnHost = "10.44.0.4";
    private static readonly int[] Loads = [0, 0, 0];
    private static readonly string[] CpuCounters = ["user", "nice", "system", "idle", "iowait", "irq", "softirq", "steal"];

    // Three sites: one open to all, one whose detail is the owner's, one that is private. The edge counts the
    // requests to all three.
    public static Dictionary<string, string?> Catalog() => new(StringComparer.Ordinal)
    {
        ["Dashboard:PublicNodes:demo-a:Alias"] = "controller",
        ["Dashboard:PublicNodes:demo-b:Alias"] = "edge",
        ["Dashboard:OwnerNetworks:0"] = "10.44.0.0/24",
        ["Dashboard:OwnerNetworks:1"] = "10.44.1.0/24",
        ["Dashboard:OwnerNames:0"] = "mine.example.test",
        ["Dashboard:SiteChecker"] = "demo-a",
        ["Dashboard:SiteCounter"] = "demo-b",
        ["Dashboard:SiteHome"] = "BG",
        ["Dashboard:Sites:0:Alias"] = "shop",
        ["Dashboard:Sites:0:Name"] = "Open shop",
        ["Dashboard:Sites:0:About"] = "Sells things",
        ["Dashboard:Sites:0:Icon"] = "food",
        ["Dashboard:Sites:0:Access"] = "public",
        ["Dashboard:Sites:0:Detail"] = "full",
        ["Dashboard:Sites:0:Url"] = "https://shop.example.test/",
        ["Dashboard:Sites:0:Node"] = "controller",
        ["Dashboard:Sites:0:Visits"] = "counted",
        ["Dashboard:Sites:0:Containers:0:Name"] = "Web",
        ["Dashboard:Sites:0:Containers:0:Node"] = "controller",
        ["Dashboard:Sites:0:Containers:0:Source"] = "k-shop-web",
        ["Dashboard:Sites:0:Containers:0:Main"] = "true",
        ["Dashboard:Sites:0:Containers:1:Name"] = "Database",
        ["Dashboard:Sites:0:Containers:1:Node"] = "controller",
        ["Dashboard:Sites:0:Containers:1:Source"] = "k-shop-db",
        ["Dashboard:Sites:1:Alias"] = "firm",
        ["Dashboard:Sites:1:Name"] = "Firm site",
        ["Dashboard:Sites:1:About"] = "A page of a firm",
        ["Dashboard:Sites:1:Icon"] = "globe",
        ["Dashboard:Sites:1:Access"] = "public",
        ["Dashboard:Sites:1:Detail"] = "status",
        ["Dashboard:Sites:1:Url"] = "https://firm.example.test/",
        ["Dashboard:Sites:1:Node"] = "controller",
        ["Dashboard:Sites:1:Visits"] = "counted",
        ["Dashboard:Sites:1:Containers:0:Name"] = "Firm web",
        ["Dashboard:Sites:1:Containers:0:Node"] = "controller",
        ["Dashboard:Sites:1:Containers:0:Source"] = "k-firm-web",
        ["Dashboard:Sites:1:Containers:0:Main"] = "true",
        ["Dashboard:Sites:2:Alias"] = "safe",
        ["Dashboard:Sites:2:Name"] = "Secret keeper",
        ["Dashboard:Sites:2:About"] = "Keeps secrets",
        ["Dashboard:Sites:2:Icon"] = "key",
        ["Dashboard:Sites:2:Access"] = "private",
        ["Dashboard:Sites:2:Detail"] = "full",
        ["Dashboard:Sites:2:Url"] = "https://safe.example.test/",
        ["Dashboard:Sites:2:Node"] = "edge",
        ["Dashboard:Sites:2:Visits"] = "counted",
        ["Dashboard:Sites:2:Containers:0:Name"] = "Keeper",
        ["Dashboard:Sites:2:Containers:0:Node"] = "edge",
        ["Dashboard:Sites:2:Containers:0:Source"] = "k-safe",
        ["Dashboard:Sites:2:Containers:0:Main"] = "true",
    };

    public static JsonObject Answered(DateTimeOffset at, double wait = 10, double? direct = 4)
    {
        var check = new JsonObject
        {
            ["at"] = Stamp(at),
            ["edge"] = new JsonObject
            {
                ["result"] = "ok", ["connectMs"] = 0.5, ["tlsMs"] = 8, ["waitMs"] = wait, ["downloadMs"] = 1.5, ["lookupMs"] = 2.5,
            },
        };
        if (direct is { } taken)
        {
            check["direct"] = new JsonObject { ["result"] = "ok", ["totalMs"] = taken };
        }

        return check;
    }

    public static JsonObject Failed(DateTimeOffset at, string result = "status", string? direct = "unreachable")
    {
        var check = new JsonObject { ["at"] = Stamp(at), ["edge"] = new JsonObject { ["result"] = result } };
        if (direct is not null)
        {
            check["direct"] = direct == "ok"
                ? new JsonObject { ["result"] = "ok", ["totalMs"] = 4 } : new JsonObject { ["result"] = direct };
        }

        return check;
    }

    public static JsonObject Site(params JsonObject[] checks) => new()
    {
        ["checks"] = new JsonArray(checks.Select(check => (JsonNode)check).ToArray()),
        ["certificateExpiresAt"] = "2027-02-01T00:00:00Z",
    };

    public static JsonObject Container(string version, long memory = 1000, double? cpu = 0.25)
    {
        var container = new JsonObject
        {
            ["state"] = "running", ["restartCount"] = 2, ["startedAt"] = "2026-12-20T10:00:00Z",
            ["createdAt"] = "2026-12-20T09:00:00Z", ["version"] = version, ["memoryUsageBytes"] = memory,
            ["memoryLimitBytes"] = 5000, ["cpuLimitCores"] = 1,
        };
        if (cpu is { } cores)
        {
            container["cpuUsageCores"] = cores;
        }

        return container;
    }

    // What the edge counted of each site: its minutes, its days and its last requests.
    public static JsonObject Counted(JsonObject[]? minutes = null, JsonObject[]? days = null, JsonObject[]? requests = null)
    {
        var site = new JsonObject();
        foreach (var (name, items) in new[] { ("minutes", minutes), ("days", days), ("requests", requests) })
        {
            if (items is not null)
            {
                site[name] = new JsonArray(items.Select(item => (JsonNode)item).ToArray());
            }
        }

        return site;
    }

    public static JsonObject Minute(
        DateTimeOffset at, int answered = 0, int moved = 0, int missing = 0, int failed = 0, int people = 0, int bots = 0, int own = 0) =>
        new()
        {
            ["at"] = Stamp(at.AddSeconds(-at.Second)), ["answered"] = answered, ["moved"] = moved, ["missing"] = missing,
            ["failed"] = failed, ["people"] = people, ["bots"] = bots, ["own"] = own,
        };

    public static JsonObject Day(DateTimeOffset at, params (string Country, int People)[] countries) => new()
    {
        ["date"] = at.UtcDateTime.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture),
        ["countries"] = new JsonObject(countries.Select(item => KeyValuePair.Create(item.Country, (JsonNode?)item.People))),
    };

    public static JsonObject Request(
        DateTimeOffset at, string result = "answered", string from = "person", bool visit = false, double? ms = 12.5, string? country = null)
    {
        var request = new JsonObject
        {
            ["at"] = at.UtcDateTime.ToString("yyyy-MM-ddTHH:mm:ss.fffZ", System.Globalization.CultureInfo.InvariantCulture),
            ["result"] = result,
            ["from"] = from,
            ["visit"] = visit,
        };
        if (ms is { } taken)
        {
            request["ms"] = taken;
        }

        if (country is not null)
        {
            request["country"] = country;
        }

        return request;
    }

    public static JsonObject Ban(string jail, string country, DateTimeOffset at) => new()
    {
        ["jail"] = jail, ["country"] = country, ["at"] = Stamp(at),
    };

    public static string Sample(
        DateTimeOffset at, JsonObject? sites = null, JsonObject? containers = null, JsonObject? visits = null,
        JsonArray? security = null)
    {
        var values = new JsonObject
        {
            ["bootId"] = "a53130e9-aba0-4468-9320-34151e87a91b",
            ["cpuTimesSeconds"] = new JsonObject(CpuCounters.Select(name => KeyValuePair.Create(name, (JsonNode?)1))),
            ["memory"] = new JsonObject
            {
                ["totalBytes"] = 4096, ["availableBytes"] = 2048, ["swapTotalBytes"] = 0, ["swapFreeBytes"] = 0,
            },
            ["loadAverage"] = JsonSerializer.SerializeToNode(Loads),
            ["uptimeSeconds"] = 42,
            ["filesystems"] = new JsonObject(),
            ["network"] = new JsonObject(),
            ["temperaturesCelsius"] = new JsonObject(),
        };
        if (sites is not null)
        {
            values["sites"] = new JsonObject { ["status"] = "available", ["observedAt"] = Stamp(at), ["sites"] = sites.DeepClone() };
        }

        if (containers is not null)
        {
            values["siteContainers"] = new JsonObject { ["status"] = "available", ["observedAt"] = Stamp(at), ["containers"] = containers.DeepClone() };
        }

        if (visits is not null)
        {
            values["visits"] = new JsonObject { ["status"] = "available", ["observedAt"] = Stamp(at), ["sites"] = visits.DeepClone() };
        }

        if (security is not null)
        {
            values["security"] = new JsonObject { ["status"] = "available", ["observedAt"] = Stamp(at), ["bans"] = security.DeepClone() };
        }

        return new JsonObject
        {
            ["schemaVersion"] = 1,
            ["sampleId"] = Guid.NewGuid().ToString(),
            ["observedAt"] = Stamp(at),
            ["kind"] = "host",
            ["values"] = values,
        }.ToJsonString();
    }

    public static async Task PostAsync(HttpClient client, string sample, bool fromEdge = false)
    {
        using var request = new HttpRequestMessage(HttpMethod.Post, "/internal/v1/telemetry")
        {
            Content = new StringContent(sample, Encoding.UTF8, "application/json"),
        };
        request.Headers.Authorization = new AuthenticationHeaderValue(
            "Bearer", fromEdge ? PulseApiFactory.OtherAgentToken : PulseApiFactory.AgentToken);
        using var response = await client.SendAsync(request);
        Assert.True(response.StatusCode == HttpStatusCode.NoContent, await response.Content.ReadAsStringAsync());
    }

    // Through the dashboard's nginx, as somebody at that address.
    public static async Task<(HttpStatusCode Status, JsonElement Body)> GetAsync(
        HttpClient client, string path, string forwardedFor, string host = OwnHost, string? origin = null, string peer = "172.18.0.5")
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, path);
        request.Headers.Host = host;
        request.Headers.Add(TestPeer.Header, peer);
        request.Headers.Add("X-Forwarded-For", forwardedFor);
        if (origin is not null)
        {
            request.Headers.Add("Origin", origin);
        }

        using var response = await client.SendAsync(request);
        Assert.True(response.Headers.CacheControl?.NoStore);
        using var body = JsonDocument.Parse(await response.Content.ReadAsStringAsync());
        return (response.StatusCode, body.RootElement.Clone());
    }

    public static async Task<JsonElement> WaitAsync(HttpClient client, string reader, Func<JsonElement, bool> condition)
    {
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        while (true)
        {
            var (status, body) = await GetAsync(client, "/api/v1/sites.json", reader);
            if (status == HttpStatusCode.OK && condition(body))
            {
                return body;
            }

            await Task.Delay(TimeSpan.FromMilliseconds(20), deadline.Token);
        }
    }

    public static JsonElement Site(JsonElement snapshot, string alias) =>
        snapshot.GetProperty("sites").EnumerateArray().Single(site => site.GetProperty("alias").GetString() == alias);

    public static string? State(JsonElement snapshot, string alias) => Site(snapshot, alias).GetProperty("state").GetString();

    public static string[] Aliases(JsonElement snapshot) =>
        [.. snapshot.GetProperty("sites").EnumerateArray().Select(site => site.GetProperty("alias").GetString()!)];

    public static string Stamp(DateTimeOffset at) =>
        at.UtcDateTime.ToString("yyyy-MM-ddTHH:mm:ssZ", System.Globalization.CultureInfo.InvariantCulture);
}
