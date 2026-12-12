using System.Text.Json;
using Microsoft.Data.Sqlite;
using Microsoft.EntityFrameworkCore;

namespace HomeLab.Pulse.Api.Visitors;

internal static class VisitorsEndpoint
{
    public const string VisitPath = "/api/v1/visits";
    public const string VisitorsPath = "/api/v1/visitors.json";

    public static void MapVisitors(this IEndpointRouteBuilder endpoints)
    {
        endpoints.MapPost(VisitPath, RecordVisitAsync)
            .AllowAnonymous()
            .Accepts<VisitRequest>("application/json")
            .Produces(StatusCodes.Status204NoContent)
            .ProducesProblem(StatusCodes.Status400BadRequest)
            .ProducesProblem(StatusCodes.Status503ServiceUnavailable);
        endpoints.MapGet(VisitorsPath, GetVisitorsAsync)
            .AllowAnonymous()
            .Produces<VisitorsSnapshot>()
            .ProducesProblem(StatusCodes.Status503ServiceUnavailable);
    }

    // The owner's networks and the home's address are never recorded: those are the owner and the machines.
    private static async Task<IResult> RecordVisitAsync(
        VisitRequest request, HttpContext context, HomeAddress home, VisitorStore store, CancellationToken cancellationToken)
    {
        context.Response.Headers.CacheControl = "no-store";
        if (VisitorAddress.FromRequest(context) is not { } address || VisitorAddress.IsOwn(address) || home.Contains(address))
        {
            return Results.NoContent();
        }

        var client = ClientSummary.FromUserAgent(context.Request.Headers.UserAgent.ToString());
        try
        {
            await store.RecordAsync(new Visit(address.ToString(), client, FromOwner: request.Owner), cancellationToken);
        }
        catch (Exception exception) when (exception is SqliteException or DbUpdateException)
        {
            return Unavailable();
        }

        return Results.NoContent();
    }

    // Full addresses only to the owner's own networks (WireGuard, the LAN); the public sees the network part.
    private static async Task<IResult> GetVisitorsAsync(HttpContext context, VisitorStore store, CancellationToken cancellationToken)
    {
        context.Response.Headers.CacheControl = "no-store";
        var viewer = VisitorAddress.FromRequest(context);
        var masked = viewer is null || !VisitorAddress.IsOwn(viewer);
        try
        {
            var snapshot = await store.ReadAsync(viewer, masked: masked, cancellationToken);
            return Results.Json(snapshot, JsonSerializerOptions.Web);
        }
        catch (SqliteException)
        {
            return Unavailable();
        }
    }

    private static IResult Unavailable() =>
        Results.Problem(statusCode: StatusCodes.Status503ServiceUnavailable, title: "Visitors are temporarily unavailable.");
}
