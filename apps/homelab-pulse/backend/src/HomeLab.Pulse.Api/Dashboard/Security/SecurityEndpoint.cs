using System.Text.Json;

namespace HomeLab.Pulse.Api.Dashboard.Security;

internal static class SecurityEndpoint
{
    public static void MapDashboardSecurity(this IEndpointRouteBuilder endpoints)
    {
        endpoints.MapGet("/api/v1/security.json", GetSecurity)
            .AllowAnonymous()
            .Produces<SecuritySnapshot>();
    }

    // The same for everyone: nothing here is kept back from a stranger.
    private static IResult GetSecurity(HttpContext context, SecurityPublication publication)
    {
        context.Response.Headers.CacheControl = "no-store";
        return Results.Json(publication.Current, JsonSerializerOptions.Web);
    }
}
