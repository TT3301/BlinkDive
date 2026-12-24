using System.Net.Http;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace BlinkDive;

internal sealed record ProviderInfo(
    [property: JsonPropertyName("id")] string Id,
    [property: JsonPropertyName("name")] string Name,
    [property: JsonPropertyName("subtitle")] string Subtitle,
    [property: JsonPropertyName("category")] string Category,
    [property: JsonPropertyName("protocol")] string Protocol,
    [property: JsonPropertyName("api")] string Api,
    [property: JsonPropertyName("env")] string[] Env,
    [property: JsonPropertyName("doc")] string Doc,
    [property: JsonPropertyName("requiresKey")] bool RequiresKey,
    [property: JsonPropertyName("popular")] bool Popular,
    [property: JsonPropertyName("rank")] int Rank,
    [property: JsonPropertyName("models")] string[] Models)
{
    public bool IsChatGpt => Protocol.Equals("chatgpt", StringComparison.OrdinalIgnoreCase);
    public bool IsJev => Protocol.Equals("jev", StringComparison.OrdinalIgnoreCase);
    public bool IsAnthropic => Protocol.Equals("anthropic", StringComparison.OrdinalIgnoreCase);
    public bool IsLocal => Category.Equals("Local", StringComparison.OrdinalIgnoreCase) ||
        Api.StartsWith("http://127.0.0.1", StringComparison.OrdinalIgnoreCase) ||
        Api.StartsWith("http://localhost", StringComparison.OrdinalIgnoreCase);

    public string SecretKeyName => Id == "typesafe-jev" ? "JevApiKey" : $"ProviderKey:{Id}";

    public string BadgeText => IsChatGpt ? "ChatGPT Login"
        : IsJev ? "Single-Control"
        : IsLocal ? "Local"
        : IsAnthropic ? "Anthropic"
        : "OpenAI API";

    public string ProtocolTag => IsChatGpt ? "OAuth / Browser"
        : IsJev ? "TypeSafe API"
        : IsAnthropic ? "Anthropic Messages"
        : IsLocal ? "Local Loopback"
        : "OpenAI-Compatible";
}

internal static class ProviderCatalog
{
    private const string ModelsDevUrl = "https://models.dev/api.json";
    private static readonly HttpClient CatalogClient = new(new SocketsHttpHandler
    {
        AllowAutoRedirect = false,
        UseCookies = false
    })
    {
        Timeout = TimeSpan.FromSeconds(30),
        MaxResponseContentBufferSize = 32 * 1024 * 1024
    };
    private static readonly JsonSerializerOptions JsonOpts = new() { PropertyNameCaseInsensitive = true };
    private static readonly object CacheGate = new();
    private static IReadOnlyList<ProviderInfo>? cached;

    private static string CacheFilePath => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "BlinkDive",
        "providers-cache.json");

    public static IReadOnlyList<ProviderInfo> All
    {
        get
        {
            lock (CacheGate)
                return cached ??= LoadInitial();
        }
    }

    private static IReadOnlyList<ProviderInfo> LoadInitial()
    {
        var embedded = LoadEmbedded();
        try
        {
            if (File.Exists(CacheFilePath))
            {
                var synced = JsonSerializer.Deserialize<List<ProviderInfo>>(File.ReadAllText(CacheFilePath), JsonOpts);
                if (synced != null && synced.Count >= embedded.Count)
                    return MergeCatalogs(embedded, synced);
            }
        }
        catch (Exception)
        {
            // Ignore malformed local cache and use embedded snapshot.
        }
        return embedded;
    }

    private static List<ProviderInfo> LoadEmbedded()
    {
        var asm = Assembly.GetExecutingAssembly();
        string? name = asm.GetManifestResourceNames()
            .FirstOrDefault(n => n.EndsWith("ProvidersCatalog.json", StringComparison.OrdinalIgnoreCase));
        if (name == null) return [];
        using var stream = asm.GetManifestResourceStream(name);
        if (stream == null) return [];
        return JsonSerializer.Deserialize<List<ProviderInfo>>(stream, JsonOpts) ?? [];
    }

    private static IReadOnlyList<ProviderInfo> MergeCatalogs(
        IEnumerable<ProviderInfo> primary,
        IEnumerable<ProviderInfo> extras)
    {
        var map = new Dictionary<string, ProviderInfo>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in extras) map[item.Id] = item;
        // Built-in / curated entries keep their official defaults & ranks.
        foreach (var item in primary)
        {
            if (map.TryGetValue(item.Id, out var live) && live.Models.Length > item.Models.Length)
                map[item.Id] = item with { Models = live.Models };
            else
                map[item.Id] = item;
        }
        return map.Values
            .OrderBy(p => p.Rank)
            .ThenBy(p => p.Name, StringComparer.OrdinalIgnoreCase)
            .ToArray();
    }

    public static ProviderInfo? Find(string? id) =>
        string.IsNullOrWhiteSpace(id)
            ? null
            : All.FirstOrDefault(p => p.Id.Equals(id.Trim(), StringComparison.OrdinalIgnoreCase));

    public static IReadOnlyList<ProviderInfo> Filter(string? query, string category)
    {
        string q = (query ?? "").Trim();
        IEnumerable<ProviderInfo> source = All;
        if (q.Length == 0)
        {
            source = category switch
            {
                // ChatGPT already has the featured Sign-in card directly above Popular.
                "Popular" => source.Where(p => p.Popular && !p.IsChatGpt),
                "All" => source,
                _ => source.Where(p => p.Category.Equals(category, StringComparison.OrdinalIgnoreCase))
            };
            return source.ToArray();
        }

        // When searching, search across ALL 300+ providers regardless of category tab!
        return source
            .Select(p => (Provider: p, Score: MatchScore(p, q)))
            .Where(x => x.Score > 0)
            .OrderByDescending(x => x.Score)
            .ThenBy(x => x.Provider.Rank)
            .ThenBy(x => x.Provider.Name, StringComparer.OrdinalIgnoreCase)
            .Select(x => x.Provider)
            .ToArray();
    }

    private static int MatchScore(ProviderInfo p, string q)
    {
        if (p.Id.Equals(q, StringComparison.OrdinalIgnoreCase) || p.Name.Equals(q, StringComparison.OrdinalIgnoreCase))
            return 100;
        if (p.Name.StartsWith(q, StringComparison.OrdinalIgnoreCase) || p.Id.StartsWith(q, StringComparison.OrdinalIgnoreCase))
            return 80;
        if (p.Name.Contains(q, StringComparison.OrdinalIgnoreCase) || p.Id.Contains(q, StringComparison.OrdinalIgnoreCase))
            return 60;
        if (p.Subtitle.Contains(q, StringComparison.OrdinalIgnoreCase) || p.Api.Contains(q, StringComparison.OrdinalIgnoreCase))
            return 40;
        if (p.Models.Any(m => m.Contains(q, StringComparison.OrdinalIgnoreCase)))
            return 25;
        return 0;
    }

    public static string NormalizeEndpoint(string baseUrl, ProviderProtocol protocol)
    {
        string trimmed = baseUrl.Trim().TrimEnd('/');
        if (trimmed.Length == 0) return "";
        if (protocol == ProviderProtocol.Anthropic)
        {
            return trimmed.EndsWith("/messages", StringComparison.OrdinalIgnoreCase)
                ? trimmed
                : trimmed + "/messages";
        }
        return trimmed.EndsWith("/chat/completions", StringComparison.OrdinalIgnoreCase)
            ? trimmed
            : trimmed + "/chat/completions";
    }

    public static string? ResolveEnvironmentKey(ProviderInfo provider)
    {
        foreach (string envName in provider.Env)
        {
            string? val = Environment.GetEnvironmentVariable(envName);
            if (!string.IsNullOrWhiteSpace(val)) return val.Trim();
        }
        if (!provider.IsJev && !provider.IsChatGpt)
        {
            string? fallback = Environment.GetEnvironmentVariable("BLINKDIVE_API_KEY");
            if (!string.IsNullOrWhiteSpace(fallback)) return fallback.Trim();
        }
        return null;
    }

    public static bool HasSavedKey(ProviderInfo provider)
    {
        string savedUrl = Preferences.ReadString($"ProviderUrl:{provider.Id}");
        return SecretStore.LoadExplicitProvider(provider, string.IsNullOrWhiteSpace(savedUrl) ? provider.Api : savedUrl).Length > 0 ||
            SecretStore.Load(provider.SecretKeyName).Length > 0;
    }

    public static string ResolveApiKey(ProviderInfo provider, string? typedKey, string? requestedUrl = null)
    {
        if (!string.IsNullOrWhiteSpace(typedKey)) return typedKey.Trim();
        string savedUrl = Preferences.ReadString($"ProviderUrl:{provider.Id}");
        if (string.IsNullOrWhiteSpace(savedUrl)) savedUrl = provider.Api;
        string endpoint = string.IsNullOrWhiteSpace(requestedUrl) ? savedUrl : requestedUrl;
        string explicitKey = SecretStore.LoadExplicitProvider(provider, endpoint);
        if (explicitKey.Length > 0) return explicitKey;
        // Existing legacy credentials must not follow an edited endpoint.
        if (!string.Equals(endpoint.TrimEnd('/'),savedUrl.TrimEnd('/'),StringComparison.OrdinalIgnoreCase)) return "";
        string saved = SecretStore.Load(provider.SecretKeyName);
        if (saved.Length > 0) return saved;
        return ResolveEnvironmentKey(provider) ?? "";
    }

    public static async Task<int> SyncFromModelsDevAsync(CancellationToken token)
    {
        using var req = new HttpRequestMessage(HttpMethod.Get, ModelsDevUrl);
        req.Headers.UserAgent.ParseAdd($"BlinkDive/{UpdateChecker.CurrentVersion()}");
        using var resp = await CatalogClient.SendAsync(req, token);
        resp.EnsureSuccessStatusCode();
        using var doc = await JsonDocument.ParseAsync(await resp.Content.ReadAsStreamAsync(token), cancellationToken: token);

        var parsed = new List<ProviderInfo>();
        foreach (var prop in doc.RootElement.EnumerateObject())
        {
            if (prop.Value.ValueKind != JsonValueKind.Object) continue;
            var obj = prop.Value;
            string id = prop.Name;
            string name = obj.TryGetProperty("name", out var n) && n.ValueKind == JsonValueKind.String ? n.GetString()! : id;
            string api = obj.TryGetProperty("api", out var a) && a.ValueKind == JsonValueKind.String ? a.GetString()!.Trim().TrimEnd('/') : "";
            string npm = obj.TryGetProperty("npm", out var np) && np.ValueKind == JsonValueKind.String ? np.GetString()! : "";
            string docUrl = obj.TryGetProperty("doc", out var d) && d.ValueKind == JsonValueKind.String ? d.GetString()! : "";
            if (api.Length == 0 || api.Contains('{') ||
                (!api.StartsWith("https://", StringComparison.OrdinalIgnoreCase) &&
                 !api.StartsWith("http://127.0.0.1", StringComparison.OrdinalIgnoreCase) &&
                 !api.StartsWith("http://localhost", StringComparison.OrdinalIgnoreCase)))
                continue;

            string proto = npm.Contains("anthropic", StringComparison.OrdinalIgnoreCase) ? "anthropic" : "openai";
            var envs = obj.TryGetProperty("env", out var ev) && ev.ValueKind == JsonValueKind.Array
                ? ev.EnumerateArray().Where(x => x.ValueKind == JsonValueKind.String).Select(x => x.GetString()!).ToArray()
                : [];
            var models = new List<string>();
            if (obj.TryGetProperty("models", out var ms) && ms.ValueKind == JsonValueKind.Object)
            {
                foreach (var mp in ms.EnumerateObject().Take(25)) models.Add(mp.Name);
            }
            bool isLocal = api.StartsWith("http://127.0.0.1", StringComparison.OrdinalIgnoreCase) ||
                           api.StartsWith("http://localhost", StringComparison.OrdinalIgnoreCase);
            string host = Uri.TryCreate(api, UriKind.Absolute, out var uri) ? uri.Host : api;
            string low = (id + " " + name + " " + api).ToLowerInvariant();
            string cat = isLocal ? "Local"
                : host.EndsWith(".cn", StringComparison.OrdinalIgnoreCase) ||
                  low.Contains("china") || low.Contains("zhipu") || low.Contains("moonshot") ||
                  low.Contains("qwen") || low.Contains("alibaba") || low.Contains("deepseek") || low.Contains("siliconflow") ||
                  low.Contains("minimax") || low.Contains("stepfun") || low.Contains("tencent") || low.Contains("baidu")
                    ? "China"
                : low.Contains("router") || low.Contains("gateway") || low.Contains("together") || low.Contains("fireworks") ||
                  low.Contains("deepinfra") || low.Contains("huggingface") || low.Contains("novita") || low.Contains("opencode")
                    ? "Aggregators"
                : "Cloud";

            parsed.Add(new ProviderInfo(
                id,
                name,
                models.Count > 0 ? $"{host} · {models.Count} models" : host,
                cat,
                proto,
                api,
                envs,
                docUrl,
                !isLocal,
                false,
                1000,
                models.ToArray()));
        }

        var merged = MergeCatalogs(LoadEmbedded(), parsed);
        lock (CacheGate) cached = merged;
        try
        {
            string? dir = Path.GetDirectoryName(CacheFilePath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            await File.WriteAllTextAsync(CacheFilePath, JsonSerializer.Serialize(merged), token);
        }
        catch (Exception)
        {
            // Non-fatal if cache cannot be written.
        }
        return merged.Count;
    }
}
