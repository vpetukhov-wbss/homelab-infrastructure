using System.Text.Json;

namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

internal static class PipelinesEndpoint
{
    public static void MapDashboardPipelines(this IEndpointRouteBuilder endpoints) =>
        endpoints.MapGet("/api/v1/pipelines.json", GetPipelines)
            .AllowAnonymous()
            .Produces<PipelinesSnapshot>()
            .ProducesProblem(StatusCodes.Status503ServiceUnavailable);

    // Stamped with the time of the answer: what is held is only as old as its last change, and a browser that
    // counts the age of a running pipeline from this time must not be told a time that is minutes old.
    // PublishedAt stays the time of the content, which is what the browser orders by.
    private static IResult GetPipelines(HttpContext context, PipelinesPublication publication, TimeProvider clock)
    {
        context.Response.Headers.CacheControl = "no-store";
        var now = clock.GetUtcNow();
        return publication.Current is { } current && (current.ExpiresAt is null || current.ExpiresAt > now)
            ? Results.Json(current.Snapshot with { GeneratedAt = now }, JsonSerializerOptions.Web)
            : Results.Problem(statusCode: StatusCodes.Status503ServiceUnavailable, title: "Pipelines are temporarily unavailable.");
    }
}
