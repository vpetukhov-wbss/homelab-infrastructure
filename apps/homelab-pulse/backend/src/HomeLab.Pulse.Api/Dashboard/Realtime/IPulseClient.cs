using HomeLab.Pulse.Api.Dashboard.Overview;
using HomeLab.Pulse.Api.Dashboard.Pipelines;
using HomeLab.Pulse.Api.Dashboard.Security;
using HomeLab.Pulse.Api.Dashboard.Sites;

namespace HomeLab.Pulse.Api.Dashboard.Realtime;

public interface IPulseClient
{
    Task TelemetryUpdated(OverviewSnapshot snapshot, CancellationToken cancellationToken);

    Task PipelinesUpdated(PipelinesSnapshot snapshot, CancellationToken cancellationToken);

    Task SitesUpdated(SitesSnapshot snapshot, CancellationToken cancellationToken);

    Task SecurityUpdated(SecuritySnapshot snapshot, CancellationToken cancellationToken);
}
