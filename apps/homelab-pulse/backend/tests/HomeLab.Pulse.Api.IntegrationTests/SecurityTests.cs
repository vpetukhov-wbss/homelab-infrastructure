using System.Net;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using Microsoft.Extensions.Time.Testing;
using Xunit;
using static HomeLab.Pulse.Api.IntegrationTests.SiteSamples;

namespace HomeLab.Pulse.Api.IntegrationTests;

// The public map of fail2ban's own bans: by jail and the country the banned address is registered to,
// never the address, and the same for the owner as for a stranger.
public sealed class SecurityTests : IDisposable
{
    private static readonly DateTimeOffset Now = new(2026, 12, 22, 8, 0, 0, TimeSpan.Zero);
    private readonly DirectoryInfo _temporary = Directory.CreateTempSubdirectory("pulse-security-tests-");
    private string DatabasePath => Path.Combine(_temporary.FullName, "pulse.db");

    [Fact]
    public async Task ABanIsReportedByJailAndCountryTheSameToOwnerAndAStranger()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now), dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        // From the edge and from an ordinary node alike: fail2ban runs on every one of them.
        await PostAsync(client, Sample(Now, security: [Ban("sshd", "KR", Now.AddMinutes(-2))]), fromEdge: true);
        await PostAsync(client, Sample(Now, security: [Ban("sshd", "RU", Now.AddMinutes(-1))]));

        foreach (var reader in new[] { Owner, Stranger })
        {
            var (status, body) = await GetAsync(client, "/api/v1/security.json", reader);
            Assert.Equal(HttpStatusCode.OK, status);
            var recent = body.GetProperty("recent").EnumerateArray().ToArray();
            Assert.Equal(["KR", "RU"], recent.Select(ban => ban.GetProperty("country").GetString()));
            Assert.All(recent, ban => Assert.Equal("sshd", ban.GetProperty("jail").GetString()));
            Assert.Equal("BG", body.GetProperty("home").GetString());
            Assert.DoesNotContain("203.0.113", body.GetRawText(), StringComparison.Ordinal);
        }
    }

    [Fact]
    public async Task ABanTheProducerReportsAgainIsKeptOnlyOnce()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now), dashboard: Catalog());
        await using var peered = TestPeer.In(app);
        using var client = peered.CreateClient();
        var at = Now.AddMinutes(-3);
        // The producer sends a short recent window again on every look, the same ban in it each time.
        await PostAsync(client, Sample(Now, security: [Ban("sshd", "KR", at)]), fromEdge: true);
        await PostAsync(client, Sample(Now.AddSeconds(15), security: [Ban("sshd", "KR", at)]), fromEdge: true);
        await PostAsync(client, Sample(Now.AddSeconds(30), security: [Ban("sshd", "KR", at)]), fromEdge: true);

        var (_, body) = await GetAsync(client, "/api/v1/security.json", Owner);
        Assert.Equal(["KR"], body.GetProperty("recent").EnumerateArray().Select(ban => ban.GetProperty("country").GetString()));
    }

    [Theory]
    // A ban always has a jail, a country and a time, and nothing else; the jail and the country have fixed shapes.
    [InlineData("""{"country":"KR","at":"2026-12-22T08:00:00Z"}""")]
    [InlineData("""{"jail":"sshd","at":"2026-12-22T08:00:00Z"}""")]
    [InlineData("""{"jail":"sshd","country":"KR"}""")]
    [InlineData("""{"jail":"SSHD","country":"KR","at":"2026-12-22T08:00:00Z"}""")]
    [InlineData("""{"jail":"sshd","country":"kr","at":"2026-12-22T08:00:00Z"}""")]
    [InlineData("""{"jail":"sshd","country":"KOR","at":"2026-12-22T08:00:00Z"}""")]
    [InlineData("""{"jail":"sshd","country":"KR","at":"2026-12-22T08:00:00"}""")]
    [InlineData("""{"jail":"sshd","country":"KR","at":"2026-12-22T08:00:00Z","address":"203.0.113.1"}""")]
    public async Task ABanOfAnotherShapeIsRefused(string ban)
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now), dashboard: Catalog());
        using var client = app.CreateClient();
        var sample = Sample(Now, security: [JsonNode.Parse(ban)!]);
        using var request = new HttpRequestMessage(HttpMethod.Post, "/internal/v1/telemetry")
        {
            Content = new StringContent(sample, Encoding.UTF8, "application/json"),
        };
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", PulseApiFactory.OtherAgentToken);
        using var response = await client.SendAsync(request);
        Assert.Equal(HttpStatusCode.UnprocessableEntity, response.StatusCode);
    }

    [Fact]
    public async Task TheLiveUpdateReachesTheOwnerAndAStrangerAlike()
    {
        await using var app = new PulseApiFactory(DatabasePath, clock: new FakeTimeProvider(Now), dashboard: Catalog());
        app.UseKestrel(0);
        using var client = app.CreateClient();
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(20));
        await using var owner = new PulseEvents(client.BaseAddress!);
        await using var stranger = new PulseEvents(client.BaseAddress!, new Dictionary<string, string>(StringComparer.Ordinal)
        {
            ["X-Forwarded-For"] = Stranger,
        });
        await owner.ConnectAsync(deadline.Token);
        await stranger.ConnectAsync(deadline.Token);

        await PostAsync(client, Sample(Now, security: [Ban("sshd", "KR", Now.AddMinutes(-1))]), fromEdge: true);

        foreach (var events in new[] { owner, stranger })
        {
            var snapshot = await events.ReadSecurityAsync(
                root => root.GetProperty("recent").GetArrayLength() > 0, deadline.Token);
            Assert.Equal("KR", snapshot.GetProperty("recent")[0].GetProperty("country").GetString());
        }
    }

    public void Dispose() => _temporary.Delete(recursive: true);
}
