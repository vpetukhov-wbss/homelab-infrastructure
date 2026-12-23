using System.Text.Json;
using Microsoft.Data.Sqlite;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

internal static class SitesEndpoint
{
    private static readonly TimeSpan DetailLifetime = TimeSpan.FromSeconds(5);

    public static void MapDashboardSites(this IEndpointRouteBuilder endpoints)
    {
        endpoints.MapGet("/api/v1/sites.json", GetSites)
            .AllowAnonymous()
            .Produces<SitesSnapshot>()
            .ProducesProblem(StatusCodes.Status503ServiceUnavailable);
        endpoints.MapGet("/api/v1/sites/{alias}.json", GetSiteAsync)
            .AllowAnonymous()
            .Produces<SiteDetail>()
            .ProducesProblem(StatusCodes.Status404NotFound)
            .ProducesProblem(StatusCodes.Status503ServiceUnavailable);
        endpoints.MapGet("/api/v1/sites/{alias}/{window}.json", GetHistoryAsync)
            .AllowAnonymous()
            .Produces<SiteHistory>()
            .ProducesProblem(StatusCodes.Status404NotFound)
            .ProducesProblem(StatusCodes.Status503ServiceUnavailable);
    }

    private static IResult GetSites(HttpContext context, SitesPublication publication, SiteAudience audience, TimeProvider clock)
    {
        context.Response.Headers.CacheControl = "no-store";
        var now = clock.GetUtcNow();
        return publication.Current is { } current && current.ExpiresAt > now
            ? Json(current.For(isOwner: audience.IsOwner(context)) with { GeneratedAt = now })
            : Unavailable();
    }

    private static Task<IResult> GetSiteAsync(string alias, HttpContext context, SiteAnswers answers, SiteDetails details) =>
        AnswerAsync(alias, context, async (site, isOwner) =>
        {
            var full = await answers.GetAsync((site.Alias, "detail"), DetailLifetime,
                token => details.ReadAsync(site, token), context.RequestAborted);
            return isOwner ? full : SitePublicView.Of(full, site);
        });

    private static Task<IResult> GetHistoryAsync(
        string alias, string window, HttpContext context, SiteAnswers answers, SiteDetails details) =>
        AnswerAsync(alias, context, async (site, isOwner) =>
        {
            if (SiteWindow.All.FirstOrDefault(item => item.Name == window) is not { } wanted)
            {
                return null;
            }

            var full = await answers.GetAsync((site.Alias, wanted.Name), wanted.Lifetime,
                token => details.ReadAsync(site, wanted, token), context.RequestAborted);
            return isOwner ? full : SitePublicView.Of(full, site);
        });

    // To a stranger a private site that is not listed is one that does not exist: the same answer, word for word.
    private static async Task<IResult> AnswerAsync<T>(string alias, HttpContext context, Func<ApprovedSite, bool, Task<T?>> read)
        where T : class
    {
        context.Response.Headers.CacheControl = "no-store";
        var services = context.RequestServices;
        var isOwner = services.GetRequiredService<SiteAudience>().IsOwner(context);
        if (services.GetRequiredService<SiteCatalog>().Find(alias) is not { } site || !(isOwner || site.IsListed))
        {
            return NotFound();
        }

        try
        {
            return await read(site, isOwner) is { } answer ? Json(answer) : NotFound();
        }
        catch (SqliteException)
        {
            return Unavailable();
        }
    }

    private static IResult Json<T>(T answer) => Results.Json(answer, JsonSerializerOptions.Web);

    private static IResult NotFound() =>
        Results.Problem(statusCode: StatusCodes.Status404NotFound, title: "There is no such site.");

    private static IResult Unavailable() =>
        Results.Problem(statusCode: StatusCodes.Status503ServiceUnavailable, title: "The sites are temporarily unavailable.");
}
