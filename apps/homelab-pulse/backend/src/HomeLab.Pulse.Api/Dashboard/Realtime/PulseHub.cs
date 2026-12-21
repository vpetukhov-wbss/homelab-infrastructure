using HomeLab.Pulse.Api.Dashboard.Sites;
using Microsoft.AspNetCore.SignalR;

namespace HomeLab.Pulse.Api.Dashboard.Realtime;

internal sealed class PulseHub(SiteAudience audience) : Hub<IPulseClient>
{
    // Everybody is in exactly one of the two. What only the owner may see is sent to the first and never to all.
    public const string OwnerGroup = "owner";
    public const string PublicGroup = "public";

    public override async Task OnConnectedAsync()
    {
        var isOwner = Context.GetHttpContext() is { } request && audience.IsOwner(request);
        await Groups.AddToGroupAsync(Context.ConnectionId, isOwner ? OwnerGroup : PublicGroup, Context.ConnectionAborted);
        await base.OnConnectedAsync();
    }
}
