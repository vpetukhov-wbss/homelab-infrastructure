using System.Net;
using HomeLab.Pulse.Api.Visitors;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// Who may see the private sites: a request from the owner's WireGuard networks, and from nowhere else. Stricter
// than VisitorAddress.IsOwn on purpose: a guest on the home's LAN is a stranger here.
internal sealed class SiteAudience
{
    private readonly IPNetwork[] _ownerNetworks;
    private readonly HashSet<string> _ownNames;

    public SiteAudience(SiteCatalog catalog, IConfiguration configuration)
    {
        _ownerNetworks = configuration.GetSection("Dashboard:OwnerNetworks").GetChildren()
            .Select(item => IPNetwork.TryParse(item.Value, out var network) && VisitorAddress.IsOwn(network)
                ? network
                : throw new InvalidOperationException("Dashboard owner networks must be private networks."))
            .ToArray();
        // The owner's own names for the dashboard, on the edge's private listener, beside the sites' names.
        var ownerNames = configuration.GetSection("Dashboard:OwnerNames").GetChildren()
            .Select(item => item.Value is { } name && Uri.CheckHostName(name) == UriHostNameType.Dns && name.Contains('.')
                ? name
                : throw new InvalidOperationException("Dashboard owner names must be host names."));
        _ownNames = catalog.Sites.Select(site => site.Url?.Host).OfType<string>().Concat(ownerNames)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);
    }

    public bool IsOwner(HttpContext context) =>
        VisitorAddress.FromRequest(context) is { } address
        && _ownerNetworks.Any(network => network.Contains(address))
        && IsOwnHost(context.Request.Host.Host)
        && IsSameSite(context.Request);

    // The owner's browser may hold a stranger's page whose name was pointed at this machine (DNS rebinding): it
    // would ask from the owner's address and be allowed to read the answer. Such a page asks by its own name.
    private bool IsOwnHost(string host) => IPAddress.TryParse(host.Trim('[', ']'), out _) || _ownNames.Contains(host);

    // A browser lets any page open a live connection anywhere, and says which page it was. Without the port: nginx
    // does not pass it on.
    private static bool IsSameSite(HttpRequest request) =>
        request.Headers.Origin is not { Count: > 0 } origin
        || (Uri.TryCreate(origin.ToString(), UriKind.Absolute, out var page)
            && string.Equals(page.Host, request.Host.Host, StringComparison.OrdinalIgnoreCase));
}
