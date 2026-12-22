namespace HomeLab.Pulse.Api.Dashboard.Security;

// The same for the owner and a stranger: a public map of scans and guessed logins, by country.
public sealed record SecuritySnapshot
{
    public required IReadOnlyList<SecurityBan> Recent { get; init; }

    // The country the lab is in, as the arcs' shared destination; null where it is not configured.
    public string? Home { get; init; }
}
