using System.Net;
using System.Net.Sockets;

namespace HomeLab.Pulse.Api.Visitors;

// Whose a request is, and how much of a visitor's address the public sees.
internal static class VisitorAddress
{
    // The owner's own networks: the LAN, the WireGuard overlay, Docker's bridges, loopback, link-local,
    // carrier-grade NAT and IPv6 unique-local. A request from one of them is the owner's or a machine's,
    // never a visitor's. None of them is reachable from the Internet.
    private static readonly IPNetwork[] OwnNetworks =
    [
        IPNetwork.Parse("0.0.0.0/8"),
        IPNetwork.Parse("10.0.0.0/8"),
        IPNetwork.Parse("100.64.0.0/10"),
        IPNetwork.Parse("127.0.0.0/8"),
        IPNetwork.Parse("169.254.0.0/16"),
        IPNetwork.Parse("172.16.0.0/12"),
        IPNetwork.Parse("192.168.0.0/16"),
        IPNetwork.Parse("::/127"),
        IPNetwork.Parse("fc00::/7"),
        IPNetwork.Parse("fe80::/10"),
    ];

    // Where a proxy that forwards for a visitor can be: the ranges the dashboard's nginx trusts itself.
    private static readonly IPNetwork[] ProxyNetworks =
    [
        IPNetwork.Parse("10.0.0.0/8"),
        IPNetwork.Parse("127.0.0.0/8"),
        IPNetwork.Parse("172.16.0.0/12"),
        IPNetwork.Parse("192.168.0.0/16"),
        IPNetwork.Parse("::1/128"),
    ];

    public static bool IsOwn(IPAddress address)
    {
        var normal = Normalize(address);
        return OwnNetworks.Any(network => network.Contains(normal));
    }

    // All of the network, not only the address it is written with: 10.0.0.0/7 holds public addresses.
    public static bool IsOwn(IPNetwork network) =>
        OwnNetworks.Any(own => own.Contains(network.BaseAddress) && own.PrefixLength <= network.PrefixLength);

    // The visitor as the dashboard's nginx forwards it. nginx learns it from Caddy on the edge, which
    // replaces whatever X-Forwarded-For the visitor sent with the address it saw; both proxies are on
    // private ranges. A peer from anywhere else is taken as it is, and its header is ignored.
    public static IPAddress? FromRequest(HttpContext context)
    {
        if (context.Connection.RemoteIpAddress is not { } peer)
        {
            return null;
        }

        var normal = Normalize(peer);
        if (!ProxyNetworks.Any(network => network.Contains(normal)))
        {
            return normal;
        }

        var forwarded = context.Request.Headers["X-Forwarded-For"].ToString();
        var last = forwarded[(forwarded.LastIndexOf(',') + 1)..].Trim();
        return IPAddress.TryParse(last, out var client) ? Normalize(client) : normal;
    }

    // What the public sees: the network, not the subscriber.
    public static string Mask(IPAddress address)
    {
        var normal = Normalize(address);
        var bytes = normal.GetAddressBytes();
        return normal.AddressFamily == AddressFamily.InterNetwork
            ? $"{bytes[0]}.{bytes[1]}.x.x"
            : $"{(bytes[0] << 8) | bytes[1]:x}:{(bytes[2] << 8) | bytes[3]:x}:x:x::";
    }

    public static IPAddress Normalize(IPAddress address)
    {
        if (address.IsIPv4MappedToIPv6)
        {
            return address.MapToIPv4();
        }

        return address.AddressFamily == AddressFamily.InterNetworkV6 && address.ScopeId != 0
            ? new IPAddress(address.GetAddressBytes())
            : address;
    }
}
