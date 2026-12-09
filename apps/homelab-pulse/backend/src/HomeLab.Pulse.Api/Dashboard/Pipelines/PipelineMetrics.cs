using System.Text.Json;
using HomeLab.Pulse.Api.Dashboard.Services;

namespace HomeLab.Pulse.Api.Dashboard.Pipelines;

// What the agent sent was checked against the contract on the way in; what is read here is checked again, field by
// field, so that one thing out of place leaves out that value and not the whole page.
internal static class PipelineMetrics
{
    private const int MaxRecent = 8;
    private const int MaxActive = 2;
    private const int MaxJobs = 12;
    private const int MaxWorkflows = 4;
    private const int MaxTextLength = 64;
    private static readonly HashSet<string> Results = new(["success", "failure", "cancelled"], StringComparer.Ordinal);
    private static readonly HashSet<string> RunStates = new(["queued", "running"], StringComparer.Ordinal);
    private static readonly HashSet<string> JobStates = new(
        ["queued", "running", "success", "failure", "cancelled", "skipped"], StringComparer.Ordinal);

    // detailed: the failures, the commits and the names of what ran are public too.
    internal static PipelineCi? Ci(JsonElement reading, bool detailed)
    {
        if (Whole(reading, "windowDays") is not { } window || Whole(reading, "runs") is not { } runs
            || Whole(reading, "succeeded") is not { } succeeded || Whole(reading, "failed") is not { } failed
            || Whole(reading, "cancelled") is not { } cancelled)
        {
            return null;
        }

        return new PipelineCi
        {
            WindowDays = window,
            Runs = detailed ? runs : null,
            Succeeded = succeeded,
            Failed = detailed ? failed : null,
            Cancelled = detailed ? cancelled : null,
            SuccessRate = detailed && succeeded + failed > 0 ? Math.Round(100.0 * succeeded / (succeeded + failed), 1) : null,
            MedianSeconds = Whole(reading, "medianSeconds"),
            SlowestSeconds = Whole(reading, "slowestSeconds"),
            Recent = Recent(reading, detailed),
            Active = Active(reading, detailed),
        };
    }

    internal static PipelineDeploy Deploy(JsonElement release, bool detailed)
    {
        var metrics = ReleaseMetrics.From(release, detailed);
        var state = detailed || metrics.DeployerState is "live" or "deploying" ? metrics.DeployerState : null;
        var deploys = HostTelemetry.Property(release, "deploys");
        var count = Whole(deploys, "count");
        return new PipelineDeploy
        {
            State = state,
            Commit = metrics.Commit,
            ReleasedAt = metrics.ReleasedAt,
            Candidate = metrics.Candidate,
            AttemptAt = state == "deploying" ? ReleaseMetrics.Time(release, "attemptAt") : null,
            CheckedAt = metrics.CheckedAt,
            Deploys = count,
            FailedDeploys = detailed && count is not null ? Whole(deploys, "failed") ?? 0 : null,
            MedianSeconds = Whole(deploys, "medianSeconds"),
            LastSeconds = Whole(deploys, "lastSeconds"),
        };
    }

    // The most recent thing the pipeline is doing; the CI reading says it is going only while it is fresh.
    internal static string? Headline(PipelineCi? ci, PipelineDeploy? deploy)
    {
        if (ci is { Active.Count: > 0 })
        {
            return ci.Active.Any(run => run.State == "running") ? "running" : "queued";
        }

        if (deploy?.State is "deploying" or "waiting")
        {
            return deploy.State;
        }

        // Without the CI reading nothing is known of what its runs are doing: not "idle".
        return ci is null ? null : "idle";
    }

    private static List<PipelineRun> Recent(JsonElement reading, bool detailed)
    {
        var runs = new List<PipelineRun>();
        foreach (var item in Items(reading, "recent"))
        {
            if (ReleaseMetrics.Word(item, "result", Results) is not { } result || (!detailed && result != "success")
                || ReleaseMetrics.Time(item, "startedAt") is not { } startedAt || Whole(item, "seconds") is not { } seconds)
            {
                continue;
            }

            runs.Add(new PipelineRun
            {
                Workflows = detailed ? Aliases(item, "workflows") : null,
                Commit = detailed ? ReleaseMetrics.ShortCommit(item, "commit") : null,
                Result = result,
                StartedAt = startedAt,
                Seconds = seconds,
            });
            if (runs.Count == MaxRecent)
            {
                break;
            }
        }

        return runs;
    }

    private static List<PipelineActiveRun> Active(JsonElement reading, bool detailed)
    {
        var runs = new List<PipelineActiveRun>();
        foreach (var item in Items(reading, "active"))
        {
            if (ReleaseMetrics.Word(item, "state", RunStates) is not { } state
                || ReleaseMetrics.Time(item, "startedAt") is not { } startedAt)
            {
                continue;
            }

            var jobs = HostTelemetry.Property(item, "jobs").ValueKind == JsonValueKind.Array ? Jobs(item) : null;
            runs.Add(new PipelineActiveRun
            {
                Workflows = detailed ? Aliases(item, "workflows") : null,
                Commit = detailed ? ReleaseMetrics.ShortCommit(item, "commit") : null,
                State = state,
                StartedAt = startedAt,
                JobsTotal = jobs?.Count,
                JobsDone = jobs?.Count(job => job.State is not ("queued" or "running")),
                Jobs = detailed ? jobs : null,
            });
            if (runs.Count == MaxActive)
            {
                break;
            }
        }

        return runs;
    }

    private static List<PipelineJob> Jobs(JsonElement run)
    {
        var jobs = new List<PipelineJob>();
        foreach (var item in Items(run, "jobs"))
        {
            if (Text(item, "name") is not { } name || ReleaseMetrics.Word(item, "state", JobStates) is not { } state)
            {
                continue;
            }

            var total = Whole(item, "stepsTotal");
            var done = Whole(item, "stepsDone");
            var steps = total is > 0 && done <= total;
            jobs.Add(new PipelineJob
            {
                Name = name,
                State = state,
                StartedAt = ReleaseMetrics.Time(item, "startedAt"),
                Step = Text(item, "step"),
                StepsDone = steps ? done : null,
                StepsTotal = steps ? total : null,
            });
            if (jobs.Count == MaxJobs)
            {
                break;
            }
        }

        return jobs;
    }

    private static IEnumerable<JsonElement> Items(JsonElement source, string name)
    {
        var items = HostTelemetry.Property(source, name);
        return items.ValueKind == JsonValueKind.Array ? items.EnumerateArray() : Array.Empty<JsonElement>();
    }

    private static int? Whole(JsonElement source, string name) =>
        HostTelemetry.Bytes(source, name) is { } number and <= int.MaxValue ? (int)number : null;

    // One to four names, each once, as a push of that many workflows has them.
    private static List<string>? Aliases(JsonElement source, string name)
    {
        var items = HostTelemetry.Property(source, name);
        if (items.ValueKind != JsonValueKind.Array || items.GetArrayLength() is < 1 or > MaxWorkflows)
        {
            return null;
        }

        var names = new List<string>(items.GetArrayLength());
        foreach (var item in items.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.String || item.GetString() is not { } text
                || !PublicCatalog.IsAlias(text) || names.Contains(text))
            {
                return null;
            }

            names.Add(text);
        }

        return names;
    }

    // Printable ASCII only, and no space at either end: it is shown as it is.
    private static string? Text(JsonElement source, string name) =>
        HostTelemetry.Property(source, name) is { ValueKind: JsonValueKind.String } value && value.GetString() is { } text
        && text.Length is > 0 and <= MaxTextLength && text.All(letter => letter is >= ' ' and <= '~')
        && text[0] != ' ' && text[^1] != ' ' ? text : null;
}
