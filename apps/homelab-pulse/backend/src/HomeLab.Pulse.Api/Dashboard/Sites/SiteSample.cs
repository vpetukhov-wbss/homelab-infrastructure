using System.Text.Json;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// An accepted sample: whose it is, when it was made and when it came, and its values.
internal readonly record struct SiteSample(string AgentId, DateTimeOffset ObservedAt, DateTimeOffset ReceivedAt, JsonElement Values);
