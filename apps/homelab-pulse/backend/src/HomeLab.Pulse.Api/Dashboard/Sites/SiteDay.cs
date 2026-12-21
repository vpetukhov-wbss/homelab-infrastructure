namespace HomeLab.Pulse.Api.Dashboard.Sites;

// One UTC day of one site, counted as the checks arrive and kept for 400 days.
internal sealed class SiteDay
{
    public const long Seconds = 86_400;

    public required string Site { get; init; }

    // Days since 1970.
    public required int Day { get; init; }

    public required long FirstAt { get; set; }

    public int Checks { get; set; }

    public int Answered { get; set; }

    public int? FastestMicroseconds { get; set; }

    public long? FastestAt { get; set; }

    public int? SlowestMicroseconds { get; set; }

    public long? SlowestAt { get; set; }

    public static int Of(long seconds) => (int)(seconds / Seconds);

    public void Count(SiteCheck check)
    {
        FirstAt = Math.Min(FirstAt, check.At);
        Checks++;
        if (check.Microseconds is not { } taken)
        {
            return;
        }

        Answered++;
        if (FastestMicroseconds is not { } fastest || taken < fastest)
        {
            (FastestMicroseconds, FastestAt) = (taken, check.At);
        }

        if (SlowestMicroseconds is not { } slowest || taken > slowest)
        {
            (SlowestMicroseconds, SlowestAt) = (taken, check.At);
        }
    }
}
