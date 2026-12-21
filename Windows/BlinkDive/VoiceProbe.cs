using System.Speech.Synthesis;
using System.Text.Json;

namespace BlinkDive;

/// <summary>
/// Plays spoken prompts through the speakers, records them with the real
/// microphone path, and checks whether a complete intent appears before the
/// utterance ends. Also checks stop and correction.
/// </summary>
internal static class VoiceProbe
{
    internal static int Run(string? outputDirectory)
    {
        string dir = string.IsNullOrWhiteSpace(outputDirectory)
            ? Path.Combine(Path.GetTempPath(), "blinkdive-voice-probe")
            : outputDirectory;
        Directory.CreateDirectory(dir);

        var report = new Dictionary<string, object?>();
        try
        {
            LocalWhisperAsr.EnsureNativeRuntimeConfigured();
            if (!LocalWhisperAsr.HasReadyModel())
                throw new InvalidOperationException("No local Whisper model is downloaded.");

            report["directEarly"] = TranscribePrompt(
                "Open Notepad and then type a longer sentence so the first command can start early.",
                dir, "early").GetAwaiter().GetResult();
            report["directStop"] = TranscribePrompt("Stop.", dir, "stop").GetAwaiter().GetResult();
            report["directCorrect"] = TranscribePrompt(
                "Open Notepad, actually open Calculator.",
                dir, "correct").GetAwaiter().GetResult();
            report["prefixScan"] = ScanPrefixes(dir).GetAwaiter().GetResult();

            var longTurn = RunTurn(
                "Open Notepad and then type a longer sentence so the first command can start early.",
                dir, "early").GetAwaiter().GetResult();
            report["early"] = longTurn;

            var stopTurn = RunTurn("Stop.", dir, "stop").GetAwaiter().GetResult();
            report["stop"] = stopTurn;

            var correctTurn = RunTurn(
                "Open Notepad, actually open Calculator.",
                dir, "correct").GetAwaiter().GetResult();
            report["correct"] = correctTurn;

            bool earlyOk = longTurn.ReadyBeforeEnd;
            bool stopOk = stopTurn.HeardStop;
            bool correctOk = correctTurn.HeardCorrection;
            report["acousticPassed"] = earlyOk && stopOk && correctOk;
            var prefixes = (List<PrefixStep>)report["prefixScan"]!;
            report["directPassed"] =
                prefixes.Any(step => step.Ready && step.Fraction < 0.85) &&
                EarlyIntent.IsStop((string?)report["directStop"] ?? "") &&
                EarlyIntent.HasCorrection((string?)report["directCorrect"] ?? "");
            File.WriteAllText(Path.Combine(dir, "voice-probe.json"),
                JsonSerializer.Serialize(report, new JsonSerializerOptions { WriteIndented = true }));
            return earlyOk && stopOk && correctOk ? 0 : 2;
        }
        catch (Exception error)
        {
            report["passed"] = false;
            report["error"] = error.GetType().Name + ": " + error.Message;
            File.WriteAllText(Path.Combine(dir, "voice-probe.json"),
                JsonSerializer.Serialize(report, new JsonSerializerOptions { WriteIndented = true }));
            return 1;
        }
    }

    private static bool DirectReady(string? text) =>
        !string.IsNullOrWhiteSpace(text) && EarlyIntent.TryReady(text, out _);

    private static async Task<string> TranscribePrompt(string prompt, string dir, string name)
    {
        string wavPath = Path.Combine(dir, name + "-prompt.wav");
        Synthesize(prompt, wavPath);
        byte[] pcm = WavToPcm16k(wavPath);
        File.WriteAllBytes(Path.Combine(dir, name + "-prompt.pcm"), pcm);
        return await LocalWhisperAsr.TranscribePcm16Async(
            pcm, LocalWhisperAsr.FindAnyDownloadedModel()?.Index ?? 0, 1, null, CancellationToken.None);
    }

    private static async Task<List<PrefixStep>> ScanPrefixes(string dir)
    {
        byte[] pcm = WavToPcm16k(Path.Combine(dir, "early-prompt.wav"));
        var steps = new List<PrefixStep>();
        foreach (double fraction in new[] { 0.28, 0.42, 0.58, 0.74, 1.0 })
        {
            int bytes = Math.Max(3200, (int)(pcm.Length * fraction) & ~1);
            var slice = pcm.AsSpan(0, Math.Min(bytes, pcm.Length)).ToArray();
            string text = await LocalWhisperAsr.TranscribePcm16Async(
                slice, LocalWhisperAsr.FastPartialTier(), 1, null, CancellationToken.None);
            bool ready = EarlyIntent.TryReady(text, out string command);
            steps.Add(new PrefixStep(fraction, text, ready, command));
        }
        return steps;
    }

    private static async Task<ProbeTurn> RunTurn(string prompt, string dir, string name)
    {
        string wavPath = Path.Combine(dir, name + "-prompt.wav");
        if (!File.Exists(wavPath)) Synthesize(prompt, wavPath);

        using var recorder = new RemoteVoiceRecorder();
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(18));
        var recordTask = recorder.RecordUtteranceAsync(stop.Token);

        var play = Task.Run(() =>
        {
            Thread.Sleep(400);
            using var synth = new SpeechSynthesizer();
            synth.Volume = 100;
            synth.Rate = -1;
            synth.SetOutputToDefaultAudioDevice();
            synth.Speak(prompt);
        });

        string? firstReady = null;
        long? readyAt = null;
        long started = Environment.TickCount64;
        bool heardStop = false;
        bool heardCorrection = false;
        var partials = new List<string>();
        var partialErrors = new List<string>();

        while (!recordTask.IsCompleted && !stop.IsCancellationRequested)
        {
            await Task.Delay(700, stop.Token).ConfigureAwait(false);
            byte[]? snap = recorder.SnapshotCaptured();
            if (snap == null || snap.Length < 9600) continue;
            string partial;
            try
            {
                partial = await LocalWhisperAsr.TranscribePcm16Async(
                    snap, LocalWhisperAsr.FastPartialTier(), 1, null, stop.Token).ConfigureAwait(false);
            }
            catch (Exception error)
            {
                partialErrors.Add(error.GetType().Name + ": " + error.Message);
                continue;
            }
            if (string.IsNullOrWhiteSpace(partial)) continue;
            partials.Add(partial);
            if (EarlyIntent.IsStop(partial)) heardStop = true;
            if (EarlyIntent.HasCorrection(partial)) heardCorrection = true;
            if (firstReady == null && EarlyIntent.TryReady(partial, out string ready))
            {
                firstReady = ready;
                readyAt = Environment.TickCount64;
            }
        }

        await play.ConfigureAwait(false);
        byte[]? pcm = await recordTask.ConfigureAwait(false);
        long ended = Environment.TickCount64;
        double rms = pcm == null ? 0 : RemoteVoiceRecorder.ComputeRms16(pcm);
        if (pcm != null)
            File.WriteAllBytes(Path.Combine(dir, name + "-mic.wav"), RemoteAsr.WrapPcm16ToWav(pcm, 16000));

        string finalText = "";
        if (pcm != null && pcm.Length >= 3200)
        {
            finalText = await LocalWhisperAsr.TranscribePcm16Async(
                pcm, LocalWhisperAsr.FindAnyDownloadedModel()?.Index ?? 0, 1, null, CancellationToken.None)
                .ConfigureAwait(false);
        }
        if (EarlyIntent.IsStop(finalText)) heardStop = true;
        if (EarlyIntent.HasCorrection(finalText)) heardCorrection = true;

        return new ProbeTurn(
            prompt,
            partials,
            partialErrors,
            firstReady,
            finalText,
            pcm?.Length ?? 0,
            Math.Round(rms, 1),
            recorder.HeardSpeech,
            readyAt != null && readyAt < ended - 200,
            heardStop,
            heardCorrection,
            ended - started,
            readyAt == null ? null : readyAt - started);
    }

    private static void Synthesize(string text, string wavPath)
    {
        using var synth = new SpeechSynthesizer();
        synth.Volume = 100;
        synth.Rate = -1;
        synth.SetOutputToWaveFile(wavPath);
        synth.Speak(text);
        synth.SetOutputToNull();
    }

    internal static byte[] WavToPcm16k(string wavPath)
    {
        using var reader = new BinaryReader(File.OpenRead(wavPath));
        if (new string(reader.ReadChars(4)) != "RIFF") throw new InvalidOperationException("Not a WAV file.");
        reader.ReadInt32();
        if (new string(reader.ReadChars(4)) != "WAVE") throw new InvalidOperationException("Not a WAV file.");
        short channels = 1;
        int sampleRate = 16000;
        short bits = 16;
        byte[]? data = null;
        while (reader.BaseStream.Position + 8 <= reader.BaseStream.Length)
        {
            string chunk = new string(reader.ReadChars(4));
            int size = reader.ReadInt32();
            if (size < 0 || reader.BaseStream.Position + size > reader.BaseStream.Length) break;
            long next = reader.BaseStream.Position + size + (size & 1);
            if (chunk == "fmt ")
            {
                reader.ReadInt16();
                channels = reader.ReadInt16();
                sampleRate = reader.ReadInt32();
                reader.ReadInt32();
                reader.ReadInt16();
                bits = reader.ReadInt16();
            }
            else if (chunk == "data")
            {
                data = reader.ReadBytes(size);
            }
            reader.BaseStream.Position = Math.Min(next, reader.BaseStream.Length);
        }
        if (data == null || bits != 16) throw new InvalidOperationException("Need 16-bit PCM WAV.");
        int frames = data.Length / (2 * Math.Max(1, (int)channels));
        if (frames == 0) return [];
        var mono = new short[frames];
        for (int i = 0; i < frames; i++)
        {
            int sum = 0;
            for (int c = 0; c < channels; c++)
                sum += BitConverter.ToInt16(data, (i * channels + c) * 2);
            mono[i] = (short)(sum / channels);
        }
        if (sampleRate == 16000)
        {
            var pcm = new byte[mono.Length * 2];
            Buffer.BlockCopy(mono, 0, pcm, 0, pcm.Length);
            return pcm;
        }
        int outFrames = Math.Max(1, (int)Math.Round(mono.Length * 16000.0 / sampleRate));
        var resampled = new byte[outFrames * 2];
        for (int i = 0; i < outFrames; i++)
        {
            double src = i * (sampleRate / 16000.0);
            int i0 = Math.Clamp((int)src, 0, mono.Length - 1);
            int i1 = Math.Min(i0 + 1, mono.Length - 1);
            double frac = src - i0;
            short sample = (short)Math.Round(mono[i0] + (mono[i1] - mono[i0]) * frac);
            resampled[i * 2] = (byte)(sample & 0xFF);
            resampled[i * 2 + 1] = (byte)((sample >> 8) & 0xFF);
        }
        return resampled;
    }

    private sealed record PrefixStep(double Fraction, string Text, bool Ready, string Command);

    private sealed record ProbeTurn(
        string Prompt,
        List<string> Partials,
        List<string> PartialErrors,
        string? FirstReady,
        string FinalText,
        int CapturedBytes,
        double CapturedRms,
        bool HeardSpeech,
        bool ReadyBeforeEnd,
        bool HeardStop,
        bool HeardCorrection,
        long DurationMs,
        long? ReadyAtMs);
}
