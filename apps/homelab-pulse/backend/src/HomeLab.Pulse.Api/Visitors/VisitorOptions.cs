namespace HomeLab.Pulse.Api.Visitors;

internal sealed class VisitorOptions
{
    public const string Section = "Visitors";

    // A public name that resolves to the home's address: the machines' own traffic leaves from it.
    // Requests from that address are never counted. Empty: nothing is resolved.
    public string? HomeName { get; init; }
}
