using System.Text.Json;
using HomeLab.Pulse.Api.Dashboard.Sites;

namespace HomeLab.Pulse.Api.Dashboard.Security;

// Takes fail2ban's own bans out of an accepted sample. The producer already kept them to a jail,
// a country and a time (pulse_agent, security_probe); this only carries them into memory.
internal sealed class SecurityRecorder(SecurityPublication publication)
{
    public const string Section = "security";

    public Task RecordAsync(SiteSample sample, CancellationToken cancellationToken)
    {
        if (HostTelemetry.Property(sample.Values, Section) is not { ValueKind: JsonValueKind.Object } section
            || HostTelemetry.Property(section, "bans") is not { ValueKind: JsonValueKind.Array } items)
        {
            return Task.CompletedTask;
        }

        var bans = items.EnumerateArray().Select(item => new SecurityBan
        {
            Jail = item.GetProperty("jail").GetString()!,
            Country = item.GetProperty("country").GetString()!,
            At = item.GetProperty("at").GetDateTimeOffset(),
        }).ToList();
        publication.Record(bans);
        return Task.CompletedTask;
    }
}
