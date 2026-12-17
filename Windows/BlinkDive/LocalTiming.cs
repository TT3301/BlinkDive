using System.Diagnostics;
using System.Globalization;
using System.Threading.Channels;

namespace BlinkDive;

internal enum TimingStage
{
    MicrophoneStart, MicrophoneReady, FirstHypothesis, TranscriptReady,
    PreviewStart, PreviewReady, Confirmed, ExecutionStart, ForegroundReady,
    UiaStart, UiaEnd, OcrStart, OcrEnd, PointerPlaced, InputSent,
    ResultVerified, Completed, Failed, Stopped
}

internal readonly record struct TimingRow(Guid Turn, TimingStage Stage, long Microseconds)
{
    internal string AsTsv() => string.Create(CultureInfo.InvariantCulture,
        $"{Turn:N}\t{Stage}\t{Microseconds}");
}

/// <summary>Disabled unless explicitly enabled before process startup. No text, screenshots,
/// labels, window information or network calls. Disk I/O never runs on the input path.</summary>
internal static class LocalTiming
{
    private static readonly AsyncLocal<Round?> Current = new();
    private static readonly Lazy<Channel<TimingRow>?> Sink = new(CreateQueue);

    internal sealed class Round
    {
        internal Guid Turn { get; } = Guid.NewGuid();
        private readonly long start = Stopwatch.GetTimestamp();
        internal TimingRow Stamp(TimingStage stage) =>
            new(Turn, stage, Stopwatch.GetElapsedTime(start).Ticks / 10);
    }

    internal readonly struct Scope(Round? previous) : IDisposable
    {
        public void Dispose() => Current.Value = previous;
    }

    internal static Round? Begin() => Sink.Value == null ? null : new Round();

    internal static Scope Enter(Round? round)
    {
        var before = Current.Value;
        Current.Value = round;
        return new Scope(before);
    }

    internal static void Mark(TimingStage stage) => Set(Current.Value, stage);

    internal static void Set(Round? round, TimingStage stage)
    {
        if (round == null) return;
        Sink.Value?.Writer.TryWrite(round.Stamp(stage));
    }

    private static Channel<TimingRow>? CreateQueue()
    {
        if (Environment.GetEnvironmentVariable("BLINKDIVE_LOCAL_TIMINGS") != "1") return null;
        var channel = Channel.CreateBounded<TimingRow>(new BoundedChannelOptions(512)
        {
            SingleReader = true,
            SingleWriter = false,
            FullMode = BoundedChannelFullMode.DropWrite
        });
        _ = Task.Run(() => WriteLocalAsync(channel.Reader, channel.Writer));
        return channel;
    }

    private static async Task WriteLocalAsync(ChannelReader<TimingRow> rows, ChannelWriter<TimingRow> writer)
    {
        try
        {
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "BlinkDive", "Diagnostics");
            if (!Path.IsPathRooted(dir)) return;
            Directory.CreateDirectory(dir);
            // Fixed filename, new capture per launch. Bound both queued and written rows.
            using var log = new StreamWriter(Path.Combine(dir, "timings.tsv"), append: false);
            await log.WriteLineAsync("turn\tstage\tmicroseconds");
            await log.FlushAsync();
            int count = 0;
            while (await rows.WaitToReadAsync().ConfigureAwait(false))
            {
                while (rows.TryRead(out var row))
                {
                    if (count++ >= 12_000) return;
                    await log.WriteLineAsync(row.AsTsv()).ConfigureAwait(false);
                }
                await log.FlushAsync().ConfigureAwait(false);
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or
            System.Security.SecurityException or NotSupportedException)
        {
            // Diagnostics must not disturb a desktop action.
        }
        finally { writer.TryComplete(); }
    }
}
