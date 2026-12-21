namespace HomeLab.Pulse.Api.Dashboard.Sites;

internal static class SiteTime
{
    public static DateTimeOffset At(long seconds) => DateTimeOffset.FromUnixTimeSeconds(seconds);

    public static double? Milliseconds(int? microseconds) => microseconds / 1000.0;
}
