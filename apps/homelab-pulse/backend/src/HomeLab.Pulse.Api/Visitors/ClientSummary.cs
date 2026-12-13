namespace HomeLab.Pulse.Api.Visitors;

// A short, public description of the browser, from its User-Agent. The header itself is not stored.
internal readonly record struct ClientSummary(string Label, bool IsBot)
{
    public const int MaxLabelLength = 40;

    private const int MaxParsedLength = 512;

    // Named crawlers first, then anything that says it is automated.
    private static readonly (string Token, string Name)[] Crawlers =
    [
        ("Googlebot", "Googlebot"),
        ("Google-InspectionTool", "Google"),
        ("GoogleOther", "Google"),
        ("bingbot", "Bingbot"),
        ("YandexBot", "YandexBot"),
        ("Baiduspider", "Baiduspider"),
        ("DuckDuckBot", "DuckDuckBot"),
        ("Applebot", "Applebot"),
        ("facebookexternalhit", "Facebook"),
        ("GPTBot", "GPTBot"),
        ("ClaudeBot", "ClaudeBot"),
        ("PerplexityBot", "PerplexityBot"),
        ("AhrefsBot", "AhrefsBot"),
        ("SemrushBot", "SemrushBot"),
        ("PetalBot", "PetalBot"),
        ("Bytespider", "Bytespider"),
        ("HeadlessChrome", "Headless Chrome"),
        ("Lighthouse", "Lighthouse"),
    ];

    private static readonly string[] Automated =
    [
        "bot", "crawl", "spider", "slurp", "headless", "curl", "wget", "python", "go-http", "java/", "okhttp",
        "scrapy", "httpclient", "axios", "node-fetch", "libwww", "phantomjs", "preview",
    ];

    // Order matters: Edge and Opera also say Chrome, and Chrome also says Safari.
    private static readonly (string Token, string Name)[] Browsers =
    [
        ("Edg/", "Edge"),
        ("EdgA/", "Edge"),
        ("EdgiOS/", "Edge"),
        ("OPR/", "Opera"),
        ("SamsungBrowser/", "Samsung Internet"),
        ("YaBrowser/", "Yandex"),
        ("Vivaldi/", "Vivaldi"),
        ("Firefox/", "Firefox"),
        ("FxiOS/", "Firefox"),
        ("CriOS/", "Chrome"),
        ("Chrome/", "Chrome"),
        ("Chromium/", "Chromium"),
        ("Safari/", "Safari"),
    ];

    private static readonly (string Token, string Name)[] Systems =
    [
        ("Windows", "Windows"),
        ("Android", "Android"),
        ("iPhone", "iOS"),
        ("iPad", "iPadOS"),
        ("CrOS", "ChromeOS"),
        ("Macintosh", "macOS"),
        ("Linux", "Linux"),
    ];

    public static ClientSummary FromUserAgent(string? userAgent)
    {
        if (string.IsNullOrWhiteSpace(userAgent))
        {
            return new ClientSummary("Unknown client", IsBot: true);
        }

        var text = userAgent.Length > MaxParsedLength ? userAgent[..MaxParsedLength] : userAgent;
        if (Find(text, Crawlers) is { } crawler)
        {
            return new ClientSummary(crawler, IsBot: true);
        }

        if (Automated.Any(token => text.Contains(token, StringComparison.OrdinalIgnoreCase)))
        {
            return new ClientSummary("Bot", IsBot: true);
        }

        var browser = Find(text, Browsers) ?? "Browser";
        return Find(text, Systems) is { } system
            ? new ClientSummary($"{browser} · {system}", IsBot: false)
            : new ClientSummary(browser, IsBot: false);
    }

    // Product tokens are case-sensitive, so "Edg/" does not match inside another word.
    private static string? Find(string text, (string Token, string Name)[] candidates) =>
        candidates.FirstOrDefault(candidate => text.Contains(candidate.Token, StringComparison.Ordinal)).Name;
}
