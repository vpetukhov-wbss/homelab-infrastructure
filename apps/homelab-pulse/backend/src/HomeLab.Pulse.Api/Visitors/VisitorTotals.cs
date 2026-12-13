namespace HomeLab.Pulse.Api.Visitors;

// The headline number. It outlives the visitor rows, which expire, so it only grows; an address
// that comes back after its row expired counts again.
internal sealed class VisitorTotals
{
    public int Id { get; init; }

    // Distinct addresses seen with a browser, without bots and the owner.
    public long Counted { get; set; }

    // When the first of them came; zero until then.
    public long StartedUtcTicks { get; set; }
}
