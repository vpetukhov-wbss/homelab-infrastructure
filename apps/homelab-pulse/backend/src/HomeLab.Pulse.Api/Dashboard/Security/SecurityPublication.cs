using HomeLab.Pulse.Api.Dashboard.Realtime;
using HomeLab.Pulse.Api.Dashboard.Sites;

namespace HomeLab.Pulse.Api.Dashboard.Security;

// Kept only here, only this long and only this many: a comet on a map, not a record of attacks.
// Every look at fail2ban's log reports a short recent window again, so a ban already held is told
// apart by its jail, country and exact time, and kept once.
internal sealed class SecurityPublication(PulseBroadcastWorker broadcasts, SiteCatalog catalog, TimeProvider clock)
{
    private static readonly TimeSpan Retained = TimeSpan.FromHours(6);
    private const int MaxRecent = 200;

    private readonly object _gate = new();
    private readonly List<SecurityBan> _recent = [];

    public SecuritySnapshot Current
    {
        get
        {
            lock (_gate)
            {
                return new SecuritySnapshot { Recent = [.. _recent], Home = catalog.Home };
            }
        }
    }

    public void Record(IReadOnlyList<SecurityBan> bans)
    {
        var added = false;
        SecuritySnapshot current;
        lock (_gate)
        {
            var now = clock.GetUtcNow();
            _recent.RemoveAll(ban => ban.At < now - Retained);
            foreach (var ban in bans)
            {
                if (ban.At > now || ban.At < now - Retained || _recent.Contains(ban))
                {
                    continue;
                }

                _recent.Add(ban);
                added = true;
            }

            if (_recent.Count > MaxRecent)
            {
                _recent.Sort((left, right) => left.At.CompareTo(right.At));
                _recent.RemoveRange(0, _recent.Count - MaxRecent);
            }

            current = new SecuritySnapshot { Recent = [.. _recent], Home = catalog.Home };
        }

        if (added)
        {
            broadcasts.Publish(current);
        }
    }
}
