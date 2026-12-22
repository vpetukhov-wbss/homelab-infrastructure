namespace HomeLab.Pulse.Api.Dashboard.Sites;

internal static class SitesRegistration
{
    public static void AddSites(this IServiceCollection services)
    {
        services.AddSingleton<SiteCatalog>();
        services.AddSingleton<SiteAudience>();
        services.AddSingleton<SiteReadings>();
        services.AddSingleton<SiteAnswers>();
        services.AddSingleton<SitesPublication>();
        services.AddScoped<SiteRecorder>();
        services.AddScoped<SiteTrafficRecorder>();
        services.AddScoped<SitesProjection>();
        services.AddScoped<SiteDetails>();
        services.AddScoped<SiteRetention>();
        services.AddHostedService<SitesWorker>();
    }
}
