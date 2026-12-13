using System.Collections.Frozen;
using System.Net;

namespace HomeLab.Pulse.Api.Visitors;

// The home's public addresses as last resolved; the maintenance worker refreshes them.
internal sealed class HomeAddress
{
    private volatile FrozenSet<IPAddress> _current = FrozenSet<IPAddress>.Empty;

    public IReadOnlyCollection<IPAddress> Current => _current;

    public bool Contains(IPAddress address) => _current.Contains(VisitorAddress.Normalize(address));

    public void Replace(IEnumerable<IPAddress> addresses) =>
        _current = addresses.Select(VisitorAddress.Normalize).ToFrozenSet();
}
