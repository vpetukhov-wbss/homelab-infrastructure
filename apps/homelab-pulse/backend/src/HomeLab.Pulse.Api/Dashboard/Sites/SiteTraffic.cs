namespace HomeLab.Pulse.Api.Dashboard.Sites;

// One minute of one site as the edge saw it, kept for 35 days: its requests by how they were answered, and the
// visits that began in it, of people, of programs and from the lab's own network. Counts only. The counter sends
// a minute again while it lasts and a little after, each time with all of it so far, so the larger count of each
// is the true one. Minute is the second since 1970 (UTC) it begins at.
internal sealed class SiteTraffic
{
    public required string Site { get; init; }

    public required long Minute { get; init; }

    public int Answered { get; set; }

    public int Moved { get; set; }

    public int Missing { get; set; }

    public int Failed { get; set; }

    public int People { get; set; }

    public int Bots { get; set; }

    public int Own { get; set; }

    public int Requests => Answered + Moved + Missing + Failed;

    public void Merge(SiteTraffic sent)
    {
        Answered = Math.Max(Answered, sent.Answered);
        Moved = Math.Max(Moved, sent.Moved);
        Missing = Math.Max(Missing, sent.Missing);
        Failed = Math.Max(Failed, sent.Failed);
        People = Math.Max(People, sent.People);
        Bots = Math.Max(Bots, sent.Bots);
        Own = Math.Max(Own, sent.Own);
    }
}

// One UTC day of one site's traffic, made again from its minutes whenever one of them changes, and kept for 400
// days, when the minutes are long gone.
internal sealed class SiteTrafficDay
{
    public required string Site { get; init; }

    // Days since 1970.
    public required int Day { get; init; }

    public int Requests { get; set; }

    public int People { get; set; }

    public int Bots { get; set; }

    public int Own { get; set; }

    public int BusiestRequests { get; set; }

    public long BusiestMinute { get; set; }
}

// How many visits of people to one site began on one UTC day from addresses registered to one country (ZZ: not
// known). The counter sends the day's count so far, so the larger one is true. Kept for 400 days.
internal sealed class SiteVisitCountry
{
    public required string Site { get; init; }

    public required int Day { get; init; }

    public required string Country { get; init; }

    public int People { get; set; }
}

// A minute in which the edge's count came: whatever was not counted in it was not asked for. Of a minute without
// one nothing is known. Kept as long as the minutes.
internal sealed class SiteCountedMinute
{
    public required long Minute { get; init; }
}
