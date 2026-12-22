namespace HomeLab.Pulse.Api.Dashboard.Security;

internal static class SecurityRegistration
{
    public static void AddSecurity(this IServiceCollection services)
    {
        services.AddSingleton<SecurityPublication>();
        services.AddScoped<SecurityRecorder>();
    }
}
