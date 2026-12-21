using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text;
using System.Text.Json;

namespace BlinkDive;

internal enum NeuralAsrKind { OpenAiCompatible, GeminiAudio }

internal sealed record NeuralAsrConfig(
    NeuralAsrKind Kind,
    string Label,
    string Url,
    string Model,
    string? ApiKey,
    string? FallbackModel = null);

/// <summary>
/// High-accuracy neural speech recognition client supporting:
/// - OpenAI Audio Transcriptions (/v1/audio/transcriptions: gpt-4o-mini-transcribe / whisper-1)
/// - Groq Whisper (whisper-large-v3-turbo)
/// - Custom / Local Whisper / Faster-Whisper / Qwen3-ASR endpoints
/// - Google Gemini 2.5 Flash native audio transcription (bilingual Chinese + English)
/// </summary>
internal sealed class RemoteAsr
{
    private readonly Uri endpoint;
    private readonly string model;
    private readonly string? fallbackModel;
    private readonly string? apiKey;
    private readonly NeuralAsrKind kind;
    private readonly HttpClient client;

    public RemoteAsr(string url, string model = "whisper-1", string? apiKey = null, HttpClient? client = null,
                     NeuralAsrKind kind = NeuralAsrKind.OpenAiCompatible, string? fallbackModel = null)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) ||
            (uri.Scheme != "https" && !(uri.Scheme == "http" && uri.IsLoopback)) ||
            uri.UserInfo.Length != 0 || uri.Fragment.Length != 0 || uri.Query.Length != 0)
            throw new InvalidOperationException("Use an HTTPS ASR endpoint or a local loopback URL.");
        endpoint = uri;
        this.model = model;
        this.fallbackModel = fallbackModel;
        this.apiKey = apiKey;
        this.kind = kind;
        this.client = client ?? ChatModel.Client;
    }

    public async Task<string> TranscribeWavAsync(byte[] wavBytes, string? language = null, CancellationToken token = default)
    {
        if (kind == NeuralAsrKind.GeminiAudio)
            return await TranscribeWithGeminiAsync(wavBytes, language, token);

        try
        {
            return await TranscribeOpenAiCompatibleAsync(wavBytes, model, language, token);
        }
        catch (InvalidOperationException) when (!string.IsNullOrWhiteSpace(fallbackModel) && fallbackModel != model)
        {
            return await TranscribeOpenAiCompatibleAsync(wavBytes, fallbackModel!, language, token);
        }
    }

    private async Task<string> TranscribeOpenAiCompatibleAsync(byte[] wavBytes, string modelId, string? language, CancellationToken token)
    {
        using var form = new MultipartFormDataContent();
        var file = new ByteArrayContent(wavBytes);
        file.Headers.ContentType = new MediaTypeHeaderValue("audio/wav");
        form.Add(file, "file", "speech.wav");
        form.Add(new StringContent(modelId), "model");
        if (!string.IsNullOrWhiteSpace(language))
            form.Add(new StringContent(language), "language");

        using var request = new HttpRequestMessage(HttpMethod.Post, endpoint) { Content = form };
        if (!string.IsNullOrWhiteSpace(apiKey))
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", apiKey);

        using var response = await client.SendAsync(request, token);
        if (!response.IsSuccessStatusCode)
            throw new InvalidOperationException($"ASR request failed (HTTP {(int)response.StatusCode}).");
        var root = await response.Content.ReadFromJsonAsync<JsonElement>(token);
        return root.TryGetProperty("text", out var text) && text.ValueKind == JsonValueKind.String
            ? text.GetString()!.Trim()
            : "";
    }

    private async Task<string> TranscribeWithGeminiAsync(byte[] wavBytes, string? language, CancellationToken token)
    {
        if (string.IsNullOrWhiteSpace(apiKey))
            throw new InvalidOperationException("Gemini API key is missing.");
        string hint = string.IsNullOrWhiteSpace(language)
            ? "Transcribe the spoken audio accurately in its original language (English, Chinese, or mixed). Output ONLY the exact spoken transcript with natural punctuation and no commentary."
            : $"Transcribe the spoken audio accurately (preferred language: {language}). Output ONLY the exact spoken transcript with no commentary.";

        string b64 = Convert.ToBase64String(wavBytes);
        using var request = new HttpRequestMessage(HttpMethod.Post, endpoint);
        request.Headers.Add("x-goog-api-key", apiKey);
        request.Content = JsonContent.Create(new
        {
            contents = new[]
            {
                new
                {
                    parts = new object[]
                    {
                        new { text = hint },
                        new { inline_data = new { mime_type = "audio/wav", data = b64 } }
                    }
                }
            },
            generationConfig = new { temperature = 0.0, maxOutputTokens = 256 }
        });

        using var response = await client.SendAsync(request, token);
        if (!response.IsSuccessStatusCode)
            throw new InvalidOperationException($"Gemini speech transcription failed (HTTP {(int)response.StatusCode}).");
        var root = await response.Content.ReadFromJsonAsync<JsonElement>(token);
        if (root.TryGetProperty("candidates", out var candidates) && candidates.GetArrayLength() > 0)
        {
            var parts = candidates[0].GetProperty("content").GetProperty("parts");
            var sb = new StringBuilder();
            foreach (var part in parts.EnumerateArray())
            {
                if (part.TryGetProperty("text", out var t) && t.ValueKind == JsonValueKind.String)
                    sb.Append(t.GetString());
            }
            return sb.ToString().Trim();
        }
        return "";
    }

    /// <summary>
    /// Returns the explicitly configured custom ASR endpoint (never borrows unrelated chat provider API keys).
    /// </summary>
    internal static NeuralAsrConfig? ResolveCustomAsr(string? customAsrUrl)
    {
        if (string.IsNullOrWhiteSpace(customAsrUrl)) return null;
        string? key = Environment.GetEnvironmentVariable("BLINKDIVE_API_KEY");
        if (string.IsNullOrWhiteSpace(key) &&
            Uri.TryCreate(customAsrUrl, UriKind.Absolute, out var uri) &&
            uri.IsLoopback)
        {
            try { key = SecretStore.Load("InstaBoxServerToken"); }
            catch (Exception) { }
        }
        if (string.IsNullOrWhiteSpace(key)) key = null;
        string model = Environment.GetEnvironmentVariable("BLINKDIVE_ASR_MODEL") ?? "whisper-1";
        return new NeuralAsrConfig(NeuralAsrKind.OpenAiCompatible, $"Custom ASR ({customAsrUrl})", customAsrUrl, model, key);
    }

    /// <summary>
    /// Automatically selects the highest-accuracy Neural ASR available from the user's configured
    /// custom endpoint or already-connected OpenAI / Groq / Gemini keys (zero extra setup required).
    /// </summary>
    internal static NeuralAsrConfig? ResolveBestNeuralAsr(string? customAsrUrl, string? activeProviderId)
    {
        if (ResolveCustomAsr(customAsrUrl) is { } custom)
            return custom;

        // 1. OpenAI Whisper / gpt-4o-mini-transcribe
        string? openaiKey = ResolveKey("openai", "OPENAI_API_KEY");
        if (!string.IsNullOrWhiteSpace(openaiKey))
        {
            return new NeuralAsrConfig(
                NeuralAsrKind.OpenAiCompatible,
                "OpenAI Neural Speech (gpt-4o-mini-transcribe)",
                "https://api.openai.com/v1/audio/transcriptions",
                "gpt-4o-mini-transcribe",
                openaiKey,
                FallbackModel: "whisper-1");
        }

        // 2. Groq Whisper Large v3 Turbo (ultra-fast bilingual Chinese + English)
        string? groqKey = ResolveKey("groq", "GROQ_API_KEY");
        if (!string.IsNullOrWhiteSpace(groqKey))
        {
            return new NeuralAsrConfig(
                NeuralAsrKind.OpenAiCompatible,
                "Groq Whisper Large v3 Turbo",
                "https://api.groq.com/openai/v1/audio/transcriptions",
                "whisper-large-v3-turbo",
                groqKey);
        }

        // 3. Google Gemini 2.5 Flash native audio transcription
        string? geminiKey = SecretStore.Load("GeminiApiKey");
        if (string.IsNullOrWhiteSpace(geminiKey)) geminiKey = ResolveKey("google", "GEMINI_API_KEY");
        if (!string.IsNullOrWhiteSpace(geminiKey))
        {
            return new NeuralAsrConfig(
                NeuralAsrKind.GeminiAudio,
                "Gemini 2.5 Flash Neural Speech",
                "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent",
                "gemini-2.5-flash",
                geminiKey);
        }

        return null;
    }

    private static string? ResolveKey(string providerId, string envVar)
    {
        if (ProviderCatalog.Find(providerId) is { } info)
        {
            string saved = SecretStore.Load(info.SecretKeyName);
            if (!string.IsNullOrWhiteSpace(saved)) return saved;
        }
        string? env = Environment.GetEnvironmentVariable(envVar);
        return string.IsNullOrWhiteSpace(env) ? null : env.Trim();
    }

    internal static byte[] WrapPcm16ToWav(byte[] pcm16Mono, int sampleRate = 16000)
    {
        using var stream = new MemoryStream(44 + pcm16Mono.Length);
        using var writer = new BinaryWriter(stream, Encoding.ASCII, leaveOpen: true);
        writer.Write(Encoding.ASCII.GetBytes("RIFF"));
        writer.Write(36 + pcm16Mono.Length);
        writer.Write(Encoding.ASCII.GetBytes("WAVE"));
        writer.Write(Encoding.ASCII.GetBytes("fmt "));
        writer.Write(16);
        writer.Write((short)1);
        writer.Write((short)1);
        writer.Write(sampleRate);
        writer.Write(sampleRate * 2);
        writer.Write((short)2);
        writer.Write((short)16);
        writer.Write(Encoding.ASCII.GetBytes("data"));
        writer.Write(pcm16Mono.Length);
        writer.Write(pcm16Mono);
        return stream.ToArray();
    }
}
