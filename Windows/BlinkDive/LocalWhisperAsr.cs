using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using Whisper.net;
using Whisper.net.Ggml;
using Whisper.net.LibraryLoader;

namespace BlinkDive;

/// <summary>
/// Built-in offline neural Whisper (whisper.cpp via Whisper.net) speech recognition engine for Windows.
/// - Runs 100% on background threads (Task.Run) so the WPF UI thread never freezes.
/// - Applies DC-offset removal, auto-gain peak normalization, and 320ms silence padding
///   so quiet laptop mics and short 1-word utterances ("hello", "你好") transcribe cleanly.
/// - Supports English, Traditional/Simplified Chinese, and 95+ languages with zero API keys.
/// </summary>
internal static class LocalWhisperAsr
{
    internal sealed record ModelSpec(
        int Index,
        string Key,
        string DisplayName,
        string FileName,
        GgmlType GgmlType,
        QuantizationType Quantization,
        long ApproxBytes);

    internal static readonly ModelSpec[] Models =
    [
        new(0, "small", "Whisper Small (466 MB · Recommended)", "ggml-small.bin", GgmlType.Small, QuantizationType.NoQuantization, 487_601_967),
        new(1, "large-v3-turbo", "Whisper Large-v3-Turbo Q5 (574 MB · Best)", "ggml-large-v3-turbo-q5_0.bin", GgmlType.LargeV3Turbo, QuantizationType.Q5_0, 574_041_195),
        new(2, "base", "Whisper Base (142 MB · Fast)", "ggml-base.bin", GgmlType.Base, QuantizationType.NoQuantization, 147_951_465),
        new(3, "tiny", "Whisper Tiny (75 MB · Lightest)", "ggml-tiny.bin", GgmlType.Tiny, QuantizationType.NoQuantization, 77_691_713)
    ];

    private static readonly SemaphoreSlim EngineLock = new(1, 1);
    private static readonly SemaphoreSlim DownloadLock = new(1, 1);
    private static readonly Dictionary<string, WhisperFactory> CachedFactories = new(StringComparer.OrdinalIgnoreCase);
    private static readonly List<string> CacheOrder = [];
    private const int MaxCachedFactories = 2;
    private static string? resolvedNativeDir;

    private static WhisperFactory GetOrLoadFactory(string modelPath)
    {
        if (CachedFactories.TryGetValue(modelPath, out var existing))
        {
            CacheOrder.Remove(modelPath);
            CacheOrder.Add(modelPath);
            return existing;
        }
        while (CachedFactories.Count >= MaxCachedFactories && CacheOrder.Count > 0)
        {
            string oldest = CacheOrder[0];
            CacheOrder.RemoveAt(0);
            if (CachedFactories.Remove(oldest, out var evicted))
                evicted.Dispose();
        }
        var created = WhisperFactory.FromPath(modelPath);
        CachedFactories[modelPath] = created;
        CacheOrder.Add(modelPath);
        return created;
    }

    private static readonly string[] Hallucinations =
    [
        "[BLANK_AUDIO]", "(blank audio)", "[SILENCE]", "(silence)", "(music)", "[MUSIC]",
        "(applause)", "[APPLAUSE]", "(laughter)", "[LAUGHTER]", "Thank you.", "Thanks for watching.",
        "Thank you for watching.", "Subtitles by", "請不吝點贊", "謝謝觀看", "感谢观看", "字幕由"
    ];

    internal static string ModelsDirectory
    {
        get
        {
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "BlinkDive", "models");
            Directory.CreateDirectory(dir);
            return dir;
        }
    }

    internal static ModelSpec GetSpec(int tierIndex) =>
        Models[Math.Clamp(tierIndex, 0, Models.Length - 1)];

    internal static string GetModelPath(int tierIndex) =>
        Path.Combine(ModelsDirectory, GetSpec(tierIndex).FileName);

    internal static bool IsModelDownloaded(int tierIndex)
    {
        string path = GetModelPath(tierIndex);
        if (!File.Exists(path)) return false;
        var info = new FileInfo(path);
        return info.Length > 20_000_000;
    }

    internal static ModelSpec? FindAnyDownloadedModel() =>
        Models.FirstOrDefault(m => IsModelDownloaded(m.Index));

    /// <summary>
    /// Fastest already-downloaded model for mid-utterance partials. Prefers Tiny,
    /// then Base, then whatever else is on disk. Never triggers a download.
    /// </summary>
    internal static int FastPartialTier()
    {
        if (IsModelDownloaded(3)) return 3;
        if (IsModelDownloaded(2)) return 2;
        return FindAnyDownloadedModel()?.Index ?? 0;
    }

    /// <summary>
    /// Responsive local fallback tier when remote GPU ASR fails or times out.
    /// Prefers Small (fast bilingual Chinese + English) -> Base -> Tiny -> Large-v3-Turbo.
    /// </summary>
    internal static int FastFallbackTier(int preferredTier)
    {
        if (IsModelDownloaded(0)) return 0; // small (~2.6s CPU, strong ZH/EN)
        if (IsModelDownloaded(2)) return 2; // base (<1s CPU)
        if (IsModelDownloaded(3)) return 3; // tiny (fastest)
        if (IsModelDownloaded(preferredTier)) return preferredTier;
        return FindAnyDownloadedModel()?.Index ?? 0;
    }

    internal static bool HasReadyModel()
    {
        try
        {
            if (FindAnyDownloadedModel() == null) return false;
            EnsureNativeRuntimeConfigured();
            return true;
        }
        catch (Exception)
        {
            return false;
        }
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool SetDllDirectory(string lpPathName);

    private static readonly string[] NativeNames =
        ["whisper.dll", "ggml-whisper.dll", "ggml-base-whisper.dll", "ggml-cpu-whisper.dll"];

    private static bool SameNativeFile(string from, string to)
    {
        if (!File.Exists(to)) return false;
        var left = new FileInfo(from);
        var right = new FileInfo(to);
        if (left.Length != right.Length) return false;
        return File.ReadAllBytes(from).AsSpan().SequenceEqual(File.ReadAllBytes(to));
    }

    private static bool NativeMirrorMatches(string source, string local) =>
        NativeNames.All(name =>
        {
            string from = Path.Combine(source, name);
            string to = Path.Combine(local, name);
            return File.Exists(from) && SameNativeFile(from, to);
        });

    internal static string EnsureNativeRuntimeConfigured()
    {
        if (resolvedNativeDir != null && File.Exists(Path.Combine(resolvedNativeDir, "whisper.dll")))
            return resolvedNativeDir;

        var candidates = new List<string>();
        void AddBase(string? root)
        {
            if (string.IsNullOrWhiteSpace(root)) return;
            string clean = root.Trim().TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            candidates.Add(Path.Combine(clean, "runtimes", "win-x64"));
            candidates.Add(clean);
        }

        if (AppContext.GetData("NATIVE_DLL_SEARCH_DIRECTORIES") is string nativeDirs)
        {
            foreach (string d in nativeDirs.Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries))
                AddBase(d);
        }
        AddBase(AppContext.BaseDirectory);

        foreach (string candidate in candidates.Distinct(StringComparer.OrdinalIgnoreCase))
        {
            string dir = candidate;
            string dll = Path.Combine(dir, "whisper.dll");
            if (File.Exists(dll))
            {
                // Single-file publish extracts natives under TEMP. Whisper.net still
                // probes the app directory, so mirror the DLLs where that loader looks.
                string local = Path.Combine(AppContext.BaseDirectory, "runtimes", "win-x64");
                if (!string.Equals(Path.GetFullPath(dir), Path.GetFullPath(local), StringComparison.OrdinalIgnoreCase))
                {
                    try
                    {
                        Directory.CreateDirectory(local);
                        foreach (string name in new[] { "whisper.dll", "ggml-whisper.dll", "ggml-base-whisper.dll", "ggml-cpu-whisper.dll" })
                        {
                            string from = Path.Combine(dir, name);
                            string to = Path.Combine(local, name);
                            if (File.Exists(from) && !SameNativeFile(from, to))
                                File.Copy(from, to, overwrite: true);
                        }
                        if (NativeMirrorMatches(dir, local)) dir = local;
                    }
                    catch (Exception) { }
                }
                RuntimeOptions.LibraryPath = dir;
                SetDllDirectory(dir);
                resolvedNativeDir = dir;
                return dir;
            }
        }
        throw new InvalidOperationException("Native Whisper runtime (whisper.dll) not found in application bundle.");
    }

    internal static void VerifyNativeLoadable()
    {
        string dir = EnsureNativeRuntimeConfigured();
        foreach (string name in new[] { "ggml-base-whisper.dll", "ggml-cpu-whisper.dll", "ggml-whisper.dll", "whisper.dll" })
        {
            string full = Path.Combine(dir, name);
            if (!File.Exists(full) || new FileInfo(full).Length < 4096)
                throw new InvalidOperationException($"Missing Whisper native dependency: {full}");
        }
        string whisperPath = Path.Combine(dir, "whisper.dll");
        if (!NativeLibrary.TryLoad(whisperPath, out nint handle))
            throw new InvalidOperationException($"Windows failed to load Whisper native DLL: {whisperPath}");
        NativeLibrary.Free(handle);
    }

    /// <summary>
    /// Pre-loads an already-downloaded Whisper model on a background thread during startup so the first
    /// voice utterance has zero cold-start delay and never stalls the UI thread.
    /// </summary>
    internal static void WarmLoadInBackground(int preferredTier)
    {
        var spec = IsModelDownloaded(preferredTier) ? GetSpec(preferredTier) : FindAnyDownloadedModel();
        if (spec == null) return;
        string path = GetModelPath(spec.Index);
        int partialTier = FastPartialTier();
        string? partialPath = IsModelDownloaded(partialTier) ? GetModelPath(partialTier) : null;
        _ = Task.Run(async () =>
        {
            try
            {
                await EngineLock.WaitAsync().ConfigureAwait(false);
                try
                {
                    EnsureNativeRuntimeConfigured();
                    if (partialPath != null)
                        _ = GetOrLoadFactory(partialPath);
                    _ = GetOrLoadFactory(path);
                }
                finally { EngineLock.Release(); }
            }
            catch (Exception) { }
        });
    }

    internal static async Task<string> EnsureModelDownloadedAsync(
        int tierIndex,
        Action<int>? onProgressPercent,
        CancellationToken token)
    {
        var spec = GetSpec(tierIndex);
        string finalPath = GetModelPath(tierIndex);
        if (IsModelDownloaded(tierIndex)) return finalPath;

        return await Task.Run(async () =>
        {
            await DownloadLock.WaitAsync(token).ConfigureAwait(false);
            try
            {
                if (IsModelDownloaded(tierIndex)) return finalPath;

                string tempPath = finalPath + ".downloading";
                try
                {
                    if (File.Exists(tempPath)) File.Delete(tempPath);
                    using var remoteStream = await WhisperGgmlDownloader.Default
                        .GetGgmlModelAsync(spec.GgmlType, spec.Quantization, token)
                        .ConfigureAwait(false);
                    await using var fileStream = new FileStream(tempPath, FileMode.Create, FileAccess.Write, FileShare.None, 81920, useAsync: true);

                    var buffer = new byte[81920];
                    long totalRead = 0;
                    int lastPercent = -1;
                    int read;
                    while ((read = await remoteStream.ReadAsync(buffer, token).ConfigureAwait(false)) > 0)
                    {
                        await fileStream.WriteAsync(buffer.AsMemory(0, read), token).ConfigureAwait(false);
                        totalRead += read;
                        int pct = Math.Clamp((int)(totalRead * 100L / Math.Max(1, spec.ApproxBytes)), 0, 99);
                        if (pct != lastPercent)
                        {
                            lastPercent = pct;
                            onProgressPercent?.Invoke(pct);
                        }
                    }
                    await fileStream.FlushAsync(token).ConfigureAwait(false);
                }
                catch
                {
                    try { if (File.Exists(tempPath)) File.Delete(tempPath); } catch (Exception) { }
                    throw;
                }

                if (File.Exists(finalPath)) File.Delete(finalPath);
                File.Move(tempPath, finalPath);
                onProgressPercent?.Invoke(100);
                return finalPath;
            }
            finally
            {
                DownloadLock.Release();
            }
        }, token).ConfigureAwait(false);
    }

    internal static async Task<string> TranscribePcm16Async(
        byte[] pcm16Mono16k,
        int tierIndex,
        int speechLanguageIndex,
        Action<string>? onStatus,
        CancellationToken token,
        bool isPartial = false)
    {
        string modelPath = GetModelPath(tierIndex);
        if (!IsModelDownloaded(tierIndex))
        {
            if (isPartial) return "";
            var spec = GetSpec(tierIndex);
            onStatus?.Invoke($"Downloading Whisper {spec.Key}…");
            modelPath = await EnsureModelDownloadedAsync(
                tierIndex,
                pct => onStatus?.Invoke($"Downloading Whisper {spec.Key} ({pct}%)…"),
                token).ConfigureAwait(false);
        }

        if (!isPartial) onStatus?.Invoke("Transcribing…");

        // Run ALL audio preprocessing, model loading, and Whisper neural inference strictly off the UI thread!
        return await Task.Run(async () =>
        {
            float[] samples = PrepareSamplesForWhisper(pcm16Mono16k);
            if (samples.Length < 4800) return "";

            // Partial passes must NEVER queue behind or steal EngineLock from final transcriptions.
            if (isPartial)
            {
                if (!await EngineLock.WaitAsync(0, token).ConfigureAwait(false))
                    return "";
            }
            else
            {
                await EngineLock.WaitAsync(token).ConfigureAwait(false);
            }
            try
            {
                token.ThrowIfCancellationRequested();
                EnsureNativeRuntimeConfigured();
                var factory = GetOrLoadFactory(modelPath);

                var builder = factory.CreateBuilder()
                    .WithThreads(Math.Clamp(Environment.ProcessorCount, 2, 8))
                    .WithNoContext()
                    .WithSingleSegment();

                if (speechLanguageIndex == 1)
                {
                    builder = builder.WithLanguage("en");
                }
                else if (speechLanguageIndex == 2)
                {
                    builder = builder.WithLanguage("zh")
                        .WithPrompt("以下是中文語音指令與日常對話。");
                }
                else
                {
                    builder = builder.WithLanguageDetection();
                }

                using var processor = builder.Build();
                var sb = new StringBuilder();
                await foreach (var segment in processor.ProcessAsync(samples, token).ConfigureAwait(false))
                {
                    token.ThrowIfCancellationRequested();
                    string part = segment.Text.Trim();
                    if (part.Length == 0 || IsHallucination(part)) continue;
                    if (sb.Length > 0 && IsAsciiWord(sb[^1]) && IsAsciiWord(part[0])) sb.Append(' ');
                    sb.Append(part);
                }
                return sb.ToString().Trim();
            }
            finally
            {
                EngineLock.Release();
            }
        }, token).ConfigureAwait(false);
    }

    internal static float[] Pcm16ToFloat(byte[] pcm16)
    {
        int count = pcm16.Length / 2;
        var samples = new float[count];
        for (int i = 0; i < count; i++)
        {
            short s = (short)(pcm16[i * 2] | (pcm16[i * 2 + 1] << 8));
            samples[i] = s / 32768f;
        }
        return samples;
    }

    /// <summary>
    /// Removes DC offset, applies peak auto-gain normalization (up to 10x for quiet laptop microphones),
    /// and pads 320ms of silence on both ends for accurate short-utterance Whisper decoding.
    /// </summary>
    internal static float[] PrepareSamplesForWhisper(byte[] pcm16)
    {
        float[] raw = Pcm16ToFloat(pcm16);
        if (raw.Length == 0) return [];

        double sum = 0;
        for (int i = 0; i < raw.Length; i++) sum += raw[i];
        float mean = (float)(sum / raw.Length);

        float peak = 0f;
        for (int i = 0; i < raw.Length; i++)
        {
            raw[i] -= mean;
            float a = MathF.Abs(raw[i]);
            if (a > peak) peak = a;
        }

        // Normalize quiet mics up to 0.85 peak (capped at 10x so silent room hiss isn't amplified into hallucinations)
        float gain = peak > 0.015f ? MathF.Min(10.0f, 0.85f / peak) : 1.0f;
        const int padSamples = 16000 * 320 / 1000; // 320 ms silence lead-in & lead-out
        var padded = new float[raw.Length + padSamples * 2];
        for (int i = 0; i < raw.Length; i++)
            padded[padSamples + i] = Math.Clamp(raw[i] * gain, -1.0f, 1.0f);
        return padded;
    }

    private static bool IsAsciiWord(char c) => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');

    private static bool IsHallucination(string text)
    {
        string trimmed = text.Trim();
        if (trimmed.StartsWith('[') && trimmed.EndsWith(']')) return true;
        if (trimmed.StartsWith('(') && trimmed.EndsWith(')')) return true;
        return Hallucinations.Any(h => trimmed.Equals(h, StringComparison.OrdinalIgnoreCase));
    }

    internal static void Shutdown()
    {
        if (!EngineLock.Wait(TimeSpan.FromMilliseconds(500)))
            return;
        try
        {
            foreach (var factory in CachedFactories.Values)
                factory.Dispose();
            CachedFactories.Clear();
            CacheOrder.Clear();
        }
        finally
        {
            EngineLock.Release();
        }
    }
}
