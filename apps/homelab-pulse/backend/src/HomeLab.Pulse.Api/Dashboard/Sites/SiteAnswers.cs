using System.Collections.Concurrent;

namespace HomeLab.Pulse.Api.Dashboard.Sites;

// The answers that take a look through many checks. Each is made at most once in its lifetime and never two at the
// same time, so any number of readers cost the database the same. Once begun an answer is made to its end, also for
// a reader who has left: otherwise one who keeps asking and leaving would keep everybody waiting.
internal sealed class SiteAnswers(TimeProvider clock, IHostApplicationLifetime application) : IDisposable
{
    private readonly ConcurrentDictionary<(string Site, string Kind), (object Answer, DateTimeOffset Until)> _held = new();
    private readonly SemaphoreSlim _oneAtATime = new(1);

    public async Task<T> GetAsync<T>(
        (string Site, string Kind) key, TimeSpan lifetime, Func<CancellationToken, Task<T>> read, CancellationToken cancellationToken)
        where T : class
    {
        if (Held<T>(key) is { } held)
        {
            return held;
        }

        await _oneAtATime.WaitAsync(cancellationToken);
        try
        {
            if (Held<T>(key) is { } made)
            {
                return made;
            }

            var answer = await read(application.ApplicationStopping);
            _held[key] = (answer, clock.GetUtcNow() + lifetime);
            return answer;
        }
        finally
        {
            _oneAtATime.Release();
        }
    }

    public void Dispose() => _oneAtATime.Dispose();

    private T? Held<T>((string Site, string Kind) key)
        where T : class =>
        _held.TryGetValue(key, out var held) && clock.GetUtcNow() < held.Until ? (T)held.Answer : null;
}
