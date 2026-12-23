using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace BlinkDive;

internal sealed record ChatGptSession(
    [property: JsonPropertyName("access_token")] string AccessToken,
    [property: JsonPropertyName("refresh_token")] string RefreshToken,
    [property: JsonPropertyName("expires_at")] long ExpiresAtUnix,
    [property: JsonPropertyName("account_id")] string? AccountId,
    [property: JsonPropertyName("email")] string? Email);

/// <summary>
/// Standalone direct ChatGPT OAuth 2.0 (PKCE S256) authentication and direct HTTPS Responses client
/// (same public browser OAuth flow used by OpenCode and Codex clients — zero Node.js or Codex CLI required).
/// Tokens are encrypted at rest with Windows DPAPI and auto-refreshed transparently.
/// </summary>
internal sealed class ChatGPTAccount : TextModel
{
    internal const string SecretKeyName = "ChatGptOAuthSession";
    internal const string ClientId = "app_EMoamEEZ73f0CkXaXp7hrann";
    internal const string AuthorizeEndpoint = "https://auth.openai.com/oauth/authorize";
    internal const string TokenEndpoint = "https://auth.openai.com/oauth/token";
    internal const string RedirectUri = "http://localhost:1455/auth/callback";
    internal const string ResponsesEndpoint = "https://chatgpt.com/backend-api/codex/responses";
    internal const string ModelsEndpoint = "https://chatgpt.com/backend-api/codex/models?client_version=1.0.0";
    internal const int CallbackPort = 1455;

    internal static readonly string[] DefaultModels =
    [
        "gpt-6.3-astra",
        "gpt-6.2-sol",
        "gpt-6.2-astra",
        "gpt-6.1-terra",
        "gpt-6.1-sol",
        "gpt-6-luna",
        "gpt-6-sol",
        "gpt-6-astra"
    ];

    private static readonly HttpClient Http = new(new SocketsHttpHandler
    {
        AllowAutoRedirect = false,
        UseCookies = false
    })
    {
        Timeout = TimeSpan.FromSeconds(120),
        MaxResponseContentBufferSize = 4 * 1024 * 1024
    };
    private readonly SemaphoreSlim refreshLock = new(1, 1);
    private ChatGptSession session;

    public string Model { get; set; } = DefaultModels[0];
    public string? Email => session.Email;
    public override string Name => "ChatGPT";

    public ChatGPTAccount(ChatGptSession initialSession, string? model = null)
    {
        session = initialSession;
        if (!string.IsNullOrWhiteSpace(model)) Model = model.Trim();
    }

    internal static ChatGPTAccount? TryRestoreSaved(string? savedModel = null)
    {
        try
        {
            string raw = SecretStore.Load(SecretKeyName);
            if (!string.IsNullOrWhiteSpace(raw))
            {
                var parsed = JsonSerializer.Deserialize<ChatGptSession>(raw);
                if (parsed != null && (!string.IsNullOrWhiteSpace(parsed.AccessToken) || !string.IsNullOrWhiteSpace(parsed.RefreshToken)))
                    return new ChatGPTAccount(parsed, savedModel);
            }
        }
        catch (Exception) { }

        // Read ~/.codex/auth.json only after the user accepted the privacy statement.
        // Tokens stay in DPAPI storage and are never uploaded to BlinkDive.
        if (!HasCodexCredentialConsent()) return null;
        try
        {
            string codexAuth = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex", "auth.json");
            if (File.Exists(codexAuth))
            {
                using var doc = JsonDocument.Parse(File.ReadAllText(codexAuth));
                if (doc.RootElement.TryGetProperty("tokens", out var tokens) && tokens.ValueKind == JsonValueKind.Object)
                {
                    string access = tokens.TryGetProperty("access_token", out var at) ? at.GetString() ?? "" : "";
                    string refresh = tokens.TryGetProperty("refresh_token", out var rt) ? rt.GetString() ?? "" : "";
                    string? idToken = tokens.TryGetProperty("id_token", out var it) ? it.GetString() : null;
                    string? accountId = tokens.TryGetProperty("account_id", out var aid) ? aid.GetString() : null;
                    if (!string.IsNullOrWhiteSpace(access) && !string.IsNullOrWhiteSpace(refresh))
                    {
                        var (jwtEmail, jwtAccount, exp) = ParseJwtMetadata(idToken ?? access);
                        var imported = new ChatGptSession(access, refresh, exp > 0 ? exp : DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 300,
                            accountId ?? jwtAccount, jwtEmail);
                        SaveSession(imported);
                        return new ChatGPTAccount(imported, savedModel);
                    }
                }
            }
        }
        catch (Exception) { }

        return null;
    }

    internal const string TranscribeEndpoint = "https://chatgpt.com/backend-api/transcribe";

    internal static bool HasCodexAuthFile() => CodexPrivacy.AuthFileExists();

    internal static bool HasSavedOAuthSession()
    {
        try
        {
            string raw = SecretStore.Load(SecretKeyName);
            return !string.IsNullOrWhiteSpace(raw);
        }
        catch (Exception) { return false; }
    }

    internal static bool HasCodexOrSavedSession()
    {
        if (HasSavedOAuthSession()) return true;
        return HasCodexCredentialConsent() && HasCodexAuthFile();
    }

    internal static bool HasCodexCredentialConsent()
    {
        try { return Preferences.ReadString(CodexPrivacy.ConsentKey) == "1"; }
        catch (Exception) { return false; }
    }

    internal static bool HasDeclinedCodexCredentials()
    {
        try { return Preferences.ReadString("CodexCredentialDeclined") == "1"; }
        catch (Exception) { return false; }
    }

    internal static void GrantCodexCredentialConsent()
    {
        try
        {
            Microsoft.Win32.Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", CodexPrivacy.ConsentKey, "1");
            Microsoft.Win32.Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", "CodexCredentialDeclined", "0");
        }
        catch (Exception) { }
    }

    internal static void RevokeCodexCredentialConsent()
    {
        try { Microsoft.Win32.Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", CodexPrivacy.ConsentKey, "0"); }
        catch (Exception) { }
    }

    internal static void DeclineCodexCredentials()
    {
        try
        {
            Microsoft.Win32.Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", CodexPrivacy.ConsentKey, "0");
            Microsoft.Win32.Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", "CodexCredentialDeclined", "1");
        }
        catch (Exception) { }
    }

    internal static bool HasCodexVoiceConsent()
    {
        try { return Preferences.ReadString(CodexPrivacy.VoiceConsentKey) == "1"; }
        catch (Exception) { return false; }
    }

    internal static void GrantCodexVoiceConsent()
    {
        try { Microsoft.Win32.Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", CodexPrivacy.VoiceConsentKey, "1"); }
        catch (Exception) { }
    }

    internal static void RevokeCodexVoiceConsent()
    {
        try { Microsoft.Win32.Registry.SetValue(@"HKEY_CURRENT_USER\Software\BlinkDive", CodexPrivacy.VoiceConsentKey, "0"); }
        catch (Exception) { }
    }

    internal async Task<string> TranscribeWavAsync(byte[] wavBytes, CancellationToken token)
    {
        var active = await EnsureValidSessionAsync(forceRefresh: false, token);
        try
        {
            return await SendTranscribeAsync(active, wavBytes, token);
        }
        catch (UnauthorizedAccessException)
        {
            active = await EnsureValidSessionAsync(forceRefresh: true, token);
            return await SendTranscribeAsync(active, wavBytes, token);
        }
    }

    internal static HttpContent BuildTranscribeMultipartContent(byte[] wavBytes, string? boundary = null)
    {
        string b = string.IsNullOrWhiteSpace(boundary)
            ? $"BlinkDive{Guid.NewGuid():N}"
            : boundary;
        // Build RFC-exact multipart headers matching macOS ChatGPTAccount.swift
        // (avoids .NET MultipartFormDataContent's unquoted name=file / filename*=utf-8'' trailer).
        byte[] head = Encoding.UTF8.GetBytes(
            $"--{b}\r\n" +
            "Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n" +
            "Content-Type: audio/wav\r\n\r\n");
        byte[] tail = Encoding.UTF8.GetBytes($"\r\n--{b}--\r\n");
        byte[] payload = new byte[head.Length + wavBytes.Length + tail.Length];
        Buffer.BlockCopy(head, 0, payload, 0, head.Length);
        Buffer.BlockCopy(wavBytes, 0, payload, head.Length, wavBytes.Length);
        Buffer.BlockCopy(tail, 0, payload, head.Length + wavBytes.Length, tail.Length);
        var content = new ByteArrayContent(payload);
        content.Headers.ContentType = MediaTypeHeaderValue.Parse($"multipart/form-data; boundary={b}");
        return content;
    }

    internal static async Task<string> SendTranscribeAsync(
        ChatGptSession active,
        byte[] wavBytes,
        CancellationToken token,
        HttpClient? clientOverride = null,
        string? endpointOverride = null)
    {
        var httpClient = clientOverride ?? Http;
        string url = endpointOverride ?? TranscribeEndpoint;
        for (int attempt = 0; attempt < 2; attempt++)
        {
            using var content = BuildTranscribeMultipartContent(wavBytes);
            using var req = new HttpRequestMessage(HttpMethod.Post, url) { Content = content };
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", active.AccessToken);
            req.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
            req.Headers.TryAddWithoutValidation("originator", "codex_cli_rs");
            if (!string.IsNullOrWhiteSpace(active.AccountId))
                req.Headers.TryAddWithoutValidation("ChatGPT-Account-ID", active.AccountId);

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(token);
            timeoutCts.CancelAfter(TimeSpan.FromSeconds(12));
            HttpResponseMessage resp;
            try
            {
                resp = await httpClient.SendAsync(req, timeoutCts.Token);
            }
            catch (OperationCanceledException) when (!token.IsCancellationRequested)
            {
                throw new TimeoutException("ChatGPT Voice request timed out after 12s.");
            }
            using (resp)
            {
                int status = (int)resp.StatusCode;
                if (resp.StatusCode == HttpStatusCode.Unauthorized)
                    throw new UnauthorizedAccessException("ChatGPT voice session expired (HTTP 401).");
                if (status is 502 or 503 or 504 && attempt == 0)
                {
                    await Task.Delay(300, token);
                    continue;
                }
                if (!resp.IsSuccessStatusCode)
                {
                    string errBody = "";
                    try { errBody = await resp.Content.ReadAsStringAsync(timeoutCts.Token); } catch (Exception) { }
                    string detail = ExtractErrorMessage(errBody);
                    if (string.IsNullOrEmpty(detail)) detail = RemoteAsr.ExtractErrorDetail(errBody);
                    throw new InvalidOperationException(
                        string.IsNullOrEmpty(detail)
                            ? $"ChatGPT Voice failed (HTTP {status})."
                            : $"ChatGPT Voice failed (HTTP {status}): {detail}");
                }
                var root = await resp.Content.ReadFromJsonAsync<JsonElement>(timeoutCts.Token);
                return root.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String
                    ? t.GetString()!.Trim()
                    : "";
            }
        }
        return "";
    }

    internal static void ClearSavedSession() => SecretStore.Delete(SecretKeyName);

    private static void SaveSession(ChatGptSession s)
    {
        try { SecretStore.Save(SecretKeyName, JsonSerializer.Serialize(s)); }
        catch (Exception) { }
    }

    /// <summary>
    /// Runs standalone OAuth 2.0 + PKCE (S256) sign-in via the user's real browser with a loopback
    /// TCP callback server on 127.0.0.1:1455 (requires no Admin privileges or Codex CLI).
    /// </summary>
    internal static async Task<ChatGPTAccount> SignInWithBrowserAsync(
        Action? onBrowserOpened,
        CancellationToken token)
    {
        string codeVerifier = Base64Url(RandomNumberGenerator.GetBytes(32));
        string codeChallenge = Base64Url(SHA256.HashData(Encoding.ASCII.GetBytes(codeVerifier)));
        string state = Base64Url(RandomNumberGenerator.GetBytes(16));

        string authUrl = BuildAuthorizeUrl(codeChallenge, state);

        using var listener = new TcpListener(IPAddress.Loopback, CallbackPort);
        try
        {
            listener.Start();
        }
        catch (SocketException)
        {
            throw new InvalidOperationException($"Port {CallbackPort} is busy. Close any other ChatGPT/Codex login window and try again.");
        }

        try
        {
            Process.Start(new ProcessStartInfo(authUrl) { UseShellExecute = true });
            onBrowserOpened?.Invoke();

            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(token);
            timeoutCts.CancelAfter(TimeSpan.FromMinutes(3));

            string? authCode = await WaitForCallbackCodeAsync(listener, state, timeoutCts.Token);
            if (string.IsNullOrWhiteSpace(authCode))
                throw new InvalidOperationException("ChatGPT sign-in did not complete.");

            var tokens = await ExchangeCodeForTokensAsync(authCode, codeVerifier, token);
            SaveSession(tokens);
            return new ChatGPTAccount(tokens);
        }
        finally
        {
            try { listener.Stop(); } catch (Exception) { }
        }
    }

    internal static string BuildAuthorizeUrl(string codeChallenge, string state)
    {
        var qs = new Dictionary<string, string>
        {
            ["response_type"] = "code",
            ["client_id"] = ClientId,
            ["redirect_uri"] = RedirectUri,
            ["scope"] = "openid profile email offline_access",
            ["code_challenge"] = codeChallenge,
            ["code_challenge_method"] = "S256",
            ["id_token_add_organizations"] = "true",
            ["codex_cli_simplified_flow"] = "true",
            ["originator"] = "codex_cli_rs",
            ["state"] = state
        };
        string query = string.Join("&", qs.Select(kv => $"{Uri.EscapeDataString(kv.Key)}={Uri.EscapeDataString(kv.Value)}"));
        return $"{AuthorizeEndpoint}?{query}";
    }

    private static async Task<string?> WaitForCallbackCodeAsync(TcpListener listener, string expectedState, CancellationToken token)
    {
        while (!token.IsCancellationRequested)
        {
            using var client = await listener.AcceptTcpClientAsync(token);
            using var stream = client.GetStream();
            var buffer = new byte[8192];
            int read = await stream.ReadAsync(buffer, token);
            if (read <= 0) continue;

            string requestText = Encoding.UTF8.GetString(buffer, 0, read);
            string firstLine = requestText.Split('\n', 2)[0].Trim();
            string[] parts = firstLine.Split(' ');
            if (parts.Length < 2) continue;

            string pathAndQuery = parts[1];
            if (!pathAndQuery.StartsWith("/auth/callback", StringComparison.OrdinalIgnoreCase))
            {
                await WriteHttpResponseAsync(stream, "404 Not Found", "<html><body>Not found.</body></html>", token);
                continue;
            }

            var query = ParseQueryString(pathAndQuery);
            if (!query.TryGetValue("state", out string? returnedState) || returnedState != expectedState)
            {
                await WriteHttpResponseAsync(stream, "400 Bad Request",
                    "<html><body style='font-family:Segoe UI,sans-serif;background:#111;color:#fff;padding:40px'><h2>Invalid sign-in state</h2><p>Please try signing in from BlinkDive again.</p></body></html>", token);
                continue;
            }

            if (query.TryGetValue("error", out string? oauthErr) && !string.IsNullOrWhiteSpace(oauthErr))
            {
                string desc = query.TryGetValue("error_description", out var d) ? d : oauthErr;
                await WriteHttpResponseAsync(stream, "400 Bad Request",
                    $"<html><body style='font-family:Segoe UI,sans-serif;background:#111;color:#fff;padding:40px'><h2>Sign-in failed</h2><p>{WebUtility.HtmlEncode(desc)}</p></body></html>", token);
                throw new InvalidOperationException($"ChatGPT sign-in failed: {desc}");
            }

            if (query.TryGetValue("code", out string? code) && !string.IsNullOrWhiteSpace(code))
            {
                await WriteHttpResponseAsync(stream, "200 OK",
                    """
                    <!doctype html><html><head><meta charset="utf-8"><title>BlinkDive</title></head>
                    <body style="font-family:'Segoe UI Variable','Segoe UI',sans-serif;background:#111;color:#fff;display:flex;align-items:center;justify-content:center;height:100vh;margin:0">
                    <div style="background:#1c1c1c;border:1px solid #2e2e2e;border-radius:12px;padding:32px 40px;text-align:center;max-width:380px">
                    <div style="font-size:20px;font-weight:600;margin-bottom:8px">Signed in to BlinkDive</div>
                    <div style="font-size:13.5px;color:#a3a3a3">Your ChatGPT account is connected. You can close this tab and return to BlinkDive.</div>
                    </div></body></html>
                    """, token);
                return code;
            }
        }
        return null;
    }

    private static async Task WriteHttpResponseAsync(NetworkStream stream, string status, string html, CancellationToken token)
    {
        byte[] body = Encoding.UTF8.GetBytes(html);
        string headers =
            $"HTTP/1.1 {status}\r\n" +
            "Content-Type: text/html; charset=utf-8\r\n" +
            $"Content-Length: {body.Length}\r\n" +
            "Connection: close\r\n\r\n";
        byte[] head = Encoding.ASCII.GetBytes(headers);
        await stream.WriteAsync(head, token);
        await stream.WriteAsync(body, token);
        await stream.FlushAsync(token);
    }

    private static async Task<ChatGptSession> ExchangeCodeForTokensAsync(string code, string codeVerifier, CancellationToken token)
    {
        using var form = new FormUrlEncodedContent(new Dictionary<string, string>
        {
            ["grant_type"] = "authorization_code",
            ["code"] = code,
            ["redirect_uri"] = RedirectUri,
            ["client_id"] = ClientId,
            ["code_verifier"] = codeVerifier
        });
        using var response = await Http.PostAsync(TokenEndpoint, form, token);
        string body = await response.Content.ReadAsStringAsync(token);
        if (!response.IsSuccessStatusCode)
            throw new InvalidOperationException($"ChatGPT token exchange failed (HTTP {(int)response.StatusCode}).");
        return ParseTokenResponse(body, null);
    }

    private async Task<ChatGptSession> EnsureValidSessionAsync(bool forceRefresh, CancellationToken token)
    {
        long now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
        if (!forceRefresh && !string.IsNullOrWhiteSpace(session.AccessToken) && session.ExpiresAtUnix > now + 90)
            return session;

        await refreshLock.WaitAsync(token);
        try
        {
            now = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
            if (!forceRefresh && !string.IsNullOrWhiteSpace(session.AccessToken) && session.ExpiresAtUnix > now + 90)
                return session;
            if (string.IsNullOrWhiteSpace(session.RefreshToken))
                throw new InvalidOperationException("ChatGPT session expired. Please sign in with ChatGPT again in Settings.");

            using var form = new FormUrlEncodedContent(new Dictionary<string, string>
            {
                ["grant_type"] = "refresh_token",
                ["refresh_token"] = session.RefreshToken,
                ["client_id"] = ClientId
            });
            using var response = await Http.PostAsync(TokenEndpoint, form, token);
            string body = await response.Content.ReadAsStringAsync(token);
            if (!response.IsSuccessStatusCode)
                throw new InvalidOperationException("ChatGPT session expired. Please sign in with ChatGPT again in Settings.");

            session = ParseTokenResponse(body, session);
            SaveSession(session);
            return session;
        }
        finally
        {
            refreshLock.Release();
        }
    }

    internal static ChatGptSession ParseTokenResponse(string json, ChatGptSession? previous)
    {
        using var doc = JsonDocument.Parse(json);
        var root = doc.RootElement;
        string access = root.TryGetProperty("access_token", out var at) ? at.GetString() ?? "" : "";
        string refresh = root.TryGetProperty("refresh_token", out var rt) && rt.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(rt.GetString())
            ? rt.GetString()! : (previous?.RefreshToken ?? "");
        string? idToken = root.TryGetProperty("id_token", out var it) && it.ValueKind == JsonValueKind.String ? it.GetString() : null;
        long expiresIn = root.TryGetProperty("expires_in", out var exp) && exp.TryGetInt64(out long sec) ? sec : 3600;
        if (string.IsNullOrWhiteSpace(access))
            throw new InvalidOperationException("ChatGPT OAuth returned no access token.");

        var (email, accountId, jwtExp) = ParseJwtMetadata(idToken ?? access);
        if (accountId == null && idToken != null)
        {
            var (_, accFromAccess, _) = ParseJwtMetadata(access);
            accountId = accFromAccess;
        }
        long expiresAt = jwtExp > 0 ? jwtExp : DateTimeOffset.UtcNow.ToUnixTimeSeconds() + expiresIn;
        return new ChatGptSession(access, refresh, expiresAt, accountId ?? previous?.AccountId, email ?? previous?.Email);
    }

    internal static (string? Email, string? AccountId, long Exp) ParseJwtMetadata(string? jwt)
    {
        if (string.IsNullOrWhiteSpace(jwt)) return (null, null, 0);
        try
        {
            string[] parts = jwt.Split('.');
            if (parts.Length < 2) return (null, null, 0);
            string payload = parts[1].Replace('-', '+').Replace('_', '/');
            payload = payload.PadRight((payload.Length + 3) / 4 * 4, '=');
            byte[] bytes = Convert.FromBase64String(payload);
            using var doc = JsonDocument.Parse(bytes);
            var root = doc.RootElement;
            string? email = root.TryGetProperty("email", out var em) && em.ValueKind == JsonValueKind.String ? em.GetString() : null;
            long exp = root.TryGetProperty("exp", out var ex) && ex.TryGetInt64(out long e) ? e : 0;
            string? accountId = null;
            if (root.TryGetProperty("https://api.openai.com/auth", out var authClaim) && authClaim.ValueKind == JsonValueKind.Object)
            {
                if (authClaim.TryGetProperty("chatgpt_account_id", out var aid) && aid.ValueKind == JsonValueKind.String)
                    accountId = aid.GetString();
            }
            return (email, accountId, exp);
        }
        catch (Exception)
        {
            return (null, null, 0);
        }
    }

    protected override async Task<ModelReply> SendAsync(string system, string prompt, CancellationToken token)
    {
        var active = await EnsureValidSessionAsync(forceRefresh: false, token);
        try
        {
            return await SendWithSessionAsync(active, system, prompt, token);
        }
        catch (UnauthorizedAccessException)
        {
            active = await EnsureValidSessionAsync(forceRefresh: true, token);
            return await SendWithSessionAsync(active, system, prompt, token);
        }
    }

    /// <summary>
    /// Dynamically fetches the live, up-to-date models enabled for this ChatGPT account from
    /// https://chatgpt.com/backend-api/codex/models so deprecated models are never shown.
    /// </summary>
    internal async Task<string[]> FetchAvailableModelsAsync(CancellationToken token)
    {
        try
        {
            var active = await EnsureValidSessionAsync(forceRefresh: false, token);
            var list = await FetchModelsWithSessionAsync(active, token);
            if (list.Length > 0) return list;
        }
        catch (UnauthorizedAccessException)
        {
            try
            {
                var refreshed = await EnsureValidSessionAsync(forceRefresh: true, token);
                var list = await FetchModelsWithSessionAsync(refreshed, token);
                if (list.Length > 0) return list;
            }
            catch (Exception) { }
        }
        catch (Exception) { }
        return DefaultModels;
    }

    private static async Task<string[]> FetchModelsWithSessionAsync(ChatGptSession active, CancellationToken token)
    {
        using var request = new HttpRequestMessage(HttpMethod.Get, ModelsEndpoint);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", active.AccessToken);
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        request.Headers.TryAddWithoutValidation("originator", "codex_cli_rs");
        request.Headers.TryAddWithoutValidation("OpenAI-Beta", "responses=experimental");
        if (!string.IsNullOrWhiteSpace(active.AccountId))
            request.Headers.TryAddWithoutValidation("ChatGPT-Account-ID", active.AccountId);

        using var response = await Http.SendAsync(request, token);
        if (response.StatusCode == HttpStatusCode.Unauthorized)
            throw new UnauthorizedAccessException("ChatGPT token rejected (401).");
        if (!response.IsSuccessStatusCode) return [];

        string body = await response.Content.ReadAsStringAsync(token);
        return ParseAvailableModelsJson(body);
    }

    internal static string[] ParseAvailableModelsJson(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (!root.TryGetProperty("models", out var arr) || arr.ValueKind != JsonValueKind.Array)
                return [];

            var entries = new List<(string Slug, int Priority, int Order)>();
            int idx = 0;
            foreach (var item in arr.EnumerateArray())
            {
                idx++;
                if (item.ValueKind != JsonValueKind.Object) continue;
                string slug = item.TryGetProperty("slug", out var s) && s.ValueKind == JsonValueKind.String
                    ? s.GetString()!.Trim()
                    : (item.TryGetProperty("id", out var idProp) && idProp.ValueKind == JsonValueKind.String ? idProp.GetString()!.Trim() : "");
                if (slug.Length == 0) continue;

                string visibility = item.TryGetProperty("visibility", out var v) && v.ValueKind == JsonValueKind.String
                    ? v.GetString()!.Trim().ToLowerInvariant() : "list";
                if (visibility is "hide" or "hidden" or "none") continue;

                int priority = item.TryGetProperty("priority", out var p) && p.TryGetInt32(out int pri) ? pri : 1000 + idx;
                entries.Add((slug, priority, idx));
            }
            return entries
                .OrderBy(e => e.Priority)
                .ThenBy(e => e.Order)
                .Select(e => e.Slug)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToArray();
        }
        catch (Exception)
        {
            return [];
        }
    }

    private async Task<ModelReply> SendWithSessionAsync(ChatGptSession active, string system, string prompt, CancellationToken token)
    {
        var payload = new
        {
            model = Model,
            instructions = string.IsNullOrWhiteSpace(system) ? "You are BlinkDive, a helpful desktop assistant." : system,
            input = new[]
            {
                new
                {
                    role = "user",
                    content = new[]
                    {
                        new { type = "input_text", text = prompt }
                    }
                }
            },
            store = false,
            stream = true
        };

        using var request = new HttpRequestMessage(HttpMethod.Post, ResponsesEndpoint);
        request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", active.AccessToken);
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));
        request.Headers.TryAddWithoutValidation("originator", "codex_cli_rs");
        if (!string.IsNullOrWhiteSpace(active.AccountId))
            request.Headers.TryAddWithoutValidation("ChatGPT-Account-ID", active.AccountId);
        request.Content = new StringContent(JsonSerializer.Serialize(payload), Encoding.UTF8, "application/json");

        using var response = await Http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token);
        if (response.StatusCode == HttpStatusCode.Unauthorized)
            throw new UnauthorizedAccessException("ChatGPT token rejected (401).");
        if (!response.IsSuccessStatusCode)
        {
            string errBody = await response.Content.ReadAsStringAsync(token);
            string detail = ExtractErrorMessage(errBody);
            throw new InvalidOperationException($"ChatGPT request failed (HTTP {(int)response.StatusCode}){(detail.Length > 0 ? $": {detail}" : ".")}");
        }

        string mediaType = response.Content.Headers.ContentType?.MediaType ?? "";
        if (mediaType.Contains("json", StringComparison.OrdinalIgnoreCase))
        {
            string jsonBody = await response.Content.ReadAsStringAsync(token);
            return ParseNonStreamingResponse(jsonBody);
        }

        using var stream = await response.Content.ReadAsStreamAsync(token);
        using var reader = new StreamReader(stream, Encoding.UTF8);
        return await ParseSseStreamAsync(reader, token);
    }

    internal static async Task<ModelReply> ParseSseStreamAsync(TextReader reader, CancellationToken token)
    {
        var text = new StringBuilder();
        string? doneText = null;
        TokenUsage? usage = null;
        string? line;
        while ((line = await reader.ReadLineAsync(token)) != null)
        {
            token.ThrowIfCancellationRequested();
            if (!line.StartsWith("data:", StringComparison.Ordinal)) continue;
            string data = line[5..].Trim();
            if (data.Length == 0 || data == "[DONE]") continue;

            JsonDocument doc;
            try { doc = JsonDocument.Parse(data); }
            catch (JsonException) { continue; }
            using var ownedDoc = doc;
            var root = ownedDoc.RootElement;
            string type = root.TryGetProperty("type", out var t) && t.ValueKind == JsonValueKind.String ? t.GetString()! : "";
            switch (type)
            {
                case "response.output_text.delta":
                    if (root.TryGetProperty("delta", out var d) && d.ValueKind == JsonValueKind.String)
                        text.Append(d.GetString());
                    break;
                case "response.output_text.done":
                    if (root.TryGetProperty("text", out var td) && td.ValueKind == JsonValueKind.String)
                        doneText = td.GetString();
                    break;
                case "response.completed":
                    if (root.TryGetProperty("response", out var resp))
                    {
                        usage = TokenUsage.Read(resp);
                        if (text.Length == 0 && string.IsNullOrWhiteSpace(doneText))
                            doneText = ExtractOutputText(resp);
                    }
                    break;
                case "response.failed":
                case "error":
                    string msg = ExtractErrorMessage(data);
                    throw new InvalidOperationException(msg.Length > 0 ? msg : "ChatGPT could not complete the request.");
            }
        }

        string finalAnswer = text.Length > 0 ? text.ToString() : (doneText ?? "");
        if (string.IsNullOrWhiteSpace(finalAnswer))
            throw new InvalidOperationException("ChatGPT returned an empty response.");
        return new ModelReply(finalAnswer.Trim(), usage, Complete: true);
    }

    private static ModelReply ParseNonStreamingResponse(string json)
    {
        using var doc = JsonDocument.Parse(json);
        var root = doc.RootElement;
        string text = ExtractOutputText(root);
        if (string.IsNullOrWhiteSpace(text))
            throw new InvalidOperationException("ChatGPT returned an empty response.");
        return new ModelReply(text.Trim(), TokenUsage.Read(root), Complete: true);
    }

    private static string ExtractOutputText(JsonElement response)
    {
        if (response.TryGetProperty("output_text", out var ot) && ot.ValueKind == JsonValueKind.String)
            return ot.GetString() ?? "";
        var sb = new StringBuilder();
        if (response.TryGetProperty("output", out var output) && output.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in output.EnumerateArray())
            {
                if (!item.TryGetProperty("content", out var content) || content.ValueKind != JsonValueKind.Array) continue;
                foreach (var block in content.EnumerateArray())
                {
                    if (block.TryGetProperty("text", out var bt) && bt.ValueKind == JsonValueKind.String)
                        sb.Append(bt.GetString());
                }
            }
        }
        return sb.ToString();
    }

    private static string ExtractErrorMessage(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.TryGetProperty("error", out var err))
            {
                if (err.ValueKind == JsonValueKind.String) return err.GetString() ?? "";
                if (err.ValueKind == JsonValueKind.Object && err.TryGetProperty("message", out var m) && m.ValueKind == JsonValueKind.String)
                    return m.GetString() ?? "";
            }
            if (root.TryGetProperty("detail", out var detail) && detail.ValueKind == JsonValueKind.String)
                return detail.GetString() ?? "";
            if (root.TryGetProperty("message", out var msg) && msg.ValueKind == JsonValueKind.String)
                return msg.GetString() ?? "";
        }
        catch (Exception) { }
        return "";
    }

    private static Dictionary<string, string> ParseQueryString(string pathAndQuery)
    {
        var dict = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        int q = pathAndQuery.IndexOf('?');
        if (q < 0 || q + 1 >= pathAndQuery.Length) return dict;
        foreach (string pair in pathAndQuery[(q + 1)..].Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            int eq = pair.IndexOf('=');
            if (eq < 0) dict[Uri.UnescapeDataString(pair)] = "";
            else dict[Uri.UnescapeDataString(pair[..eq])] = Uri.UnescapeDataString(pair[(eq + 1)..].Replace('+', ' '));
        }
        return dict;
    }

    private static string Base64Url(byte[] bytes) =>
        Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}
