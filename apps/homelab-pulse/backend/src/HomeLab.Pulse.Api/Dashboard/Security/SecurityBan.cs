namespace HomeLab.Pulse.Api.Dashboard.Security;

// A ban fail2ban already made, told only by jail, country and when: never the address it banned.
public sealed record SecurityBan
{
    public required string Jail { get; init; }

    public required string Country { get; init; }

    public required DateTimeOffset At { get; init; }
}
