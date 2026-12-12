namespace HomeLab.Pulse.Api.Visitors;

internal static class VisitorRegistration
{
    public static void AddVisitors(this IServiceCollection services, IConfiguration configuration)
    {
        services.AddOptions<VisitorOptions>()
            .Bind(configuration.GetSection(VisitorOptions.Section))
            .Validate(options => string.IsNullOrEmpty(options.HomeName)
                || Uri.CheckHostName(options.HomeName) == UriHostNameType.Dns,
                "Visitors:HomeName must be a DNS name.")
            .ValidateOnStart();
        services.AddSingleton<HomeAddress>();
        services.AddScoped<VisitorStore>();
        services.AddHostedService<VisitorMaintenanceWorker>();
    }
}
