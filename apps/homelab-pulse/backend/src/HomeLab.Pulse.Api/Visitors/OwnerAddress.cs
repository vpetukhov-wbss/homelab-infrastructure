namespace HomeLab.Pulse.Api.Visitors;

// A public address the owner's own browser reported from. Visits from it are not recorded until the mark expires.
internal sealed class OwnerAddress
{
    public required string Address { get; init; }

    public long UntilUtcTicks { get; set; }
}
