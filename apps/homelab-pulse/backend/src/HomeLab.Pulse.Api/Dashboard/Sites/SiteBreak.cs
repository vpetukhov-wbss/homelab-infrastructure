namespace HomeLab.Pulse.Api.Dashboard.Sites;

// What ends a run of good checks: an outage, or a time in which nobody checked (Cause is None). It begins at the
// first failed check, or at the last one before the silence; it ends at the first good one, or the next one at all.
internal sealed class SiteBreak
{
    // The checks come every 15 seconds. Longer than this without one, and nobody knows how the site was.
    public const long GapSeconds = 120;

    public required string Site { get; init; }

    public required long StartedAt { get; init; }

    public required long LastFailedAt { get; set; }

    public long? EndedAt { get; set; }

    public required SiteFailure Cause { get; init; }

    public bool IsOutage => Cause != SiteFailure.None;

    // When the checks stop in the middle of an outage nobody knows how long it went on: it is told as far as it was
    // seen, which is also what the next check will make of it.
    public long? EndAsOf(long now) => EndedAt ?? (now - LastFailedAt > GapSeconds ? LastFailedAt : null);

    // Goes through the checks after `previous`, in time order, and returns the breaks that begin there. One failed
    // check is not an outage; two in a row are. `open` is the outage that `previous` belongs to: it is carried on.
    public static List<SiteBreak> Fold(SiteCheck? previous, SiteBreak? open, IEnumerable<SiteCheck> checks)
    {
        var found = new List<SiteBreak>();
        foreach (var check in checks)
        {
            if (previous is not null && check.At - previous.At > GapSeconds)
            {
                if (open is not null)
                {
                    open.EndedAt = open.LastFailedAt;
                    open = null;
                }

                found.Add(new SiteBreak
                {
                    Site = check.Site,
                    StartedAt = previous.At,
                    LastFailedAt = previous.At,
                    EndedAt = check.At,
                    Cause = SiteFailure.None,
                });
                previous = null;
            }

            if (!check.Failed)
            {
                if (open is not null)
                {
                    open.EndedAt = check.At;
                    open = null;
                }
            }
            else if (open is not null)
            {
                open.LastFailedAt = check.At;
            }
            else if (previous is { Failed: true })
            {
                open = new SiteBreak
                {
                    Site = check.Site,
                    StartedAt = previous.At,
                    LastFailedAt = check.At,
                    Cause = check.Failure,
                };
                found.Add(open);
            }

            previous = check;
        }

        return found;
    }
}
