using HomeLab.Pulse.Api.Dashboard.Overview;
using HomeLab.Pulse.Api.Dashboard.Pipelines;

namespace HomeLab.Pulse.Api.Dashboard.Realtime;

public interface IPulseClient
{
    Task TelemetryUpdated(OverviewSnapshot snapshot, CancellationToken cancellationToken);

    Task PipelinesUpdated(PipelinesSnapshot snapshot, CancellationToken cancellationToken);
}
