namespace HomeLab.Pulse.Api.Visitors;

// One page load, from a public address that is neither the owner's network nor the home.
internal sealed record Visit(string Address, ClientSummary Client, bool FromOwner);
