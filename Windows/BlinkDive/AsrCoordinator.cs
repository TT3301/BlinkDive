using System;
using System.Diagnostics;
using System.Threading;
using System.Threading.Tasks;

namespace BlinkDive;

internal enum AsrPhase
{
    Idle,
    Transcribing,
    Fallback,
    Cancelling
}

internal sealed record AsrProgressSnapshot(
    AsrPhase Phase,
    string EngineLabel,
    TimeSpan Elapsed,
    int PendingCount,
    int DroppedCount,
    string? Note = null);

/// <summary>
/// Prevents unbounded speech recognition queuing and hangs:
/// - At most 1 active transcription plus 1 latest pending segment (older queued segments are coalesced).
/// - Exposes live phase, engine label, elapsed time, and pending count for real progress UI.
/// - Cancels active HTTP / local Whisper work immediately when the user stops/cancels.
/// - Circuit-breaks repeatedly failing remote ASR endpoints briefly so utterances don't stall on every turn.
/// </summary>
internal sealed class AsrCoordinator
{
    private readonly object gate = new();
    private readonly TimeSpan remoteCooldown;
    private readonly Func<long> nowTicks;
    private readonly Func<byte[], CancellationToken, Action<AsrPhase, string, string?>, Task<string>> transcribe;
    private readonly Action<string>? onCompleted;
    private readonly Action<string>? onError;
    private readonly Action<AsrProgressSnapshot>? onStatus;
    private readonly Action? onCancelled;

    private bool running;
    private bool cancelling;
    private int pendingCount;
    private int droppedCount;
    private int generation;
    private byte[]? pendingPcm;
    private CancellationTokenSource? activeCts;
    private Stopwatch? activeClock;
    private AsrPhase phase = AsrPhase.Idle;
    private string engineLabel = "";
    private string? note;

    private int consecutiveRemoteFailures;
    private long remoteOpenUntilTicks;

    public AsrCoordinator(
        Func<byte[], CancellationToken, Action<AsrPhase, string, string?>, Task<string>> transcribe,
        Action<string>? onCompleted = null,
        Action<string>? onError = null,
        Action<AsrProgressSnapshot>? onStatus = null,
        Action? onCancelled = null,
        TimeSpan? remoteCooldown = null,
        Func<long>? nowTicks = null)
    {
        this.transcribe = transcribe;
        this.onCompleted = onCompleted;
        this.onError = onError;
        this.onStatus = onStatus;
        this.onCancelled = onCancelled;
        this.remoteCooldown = remoteCooldown ?? TimeSpan.FromSeconds(30);
        this.nowTicks = nowTicks ?? (() => Environment.TickCount64);
    }

    internal bool IsBusy { get { lock (gate) return running; } }
    internal int PendingCount { get { lock (gate) return pendingCount; } }
    internal int DroppedCount { get { lock (gate) return droppedCount; } }

    internal bool ShouldSkipRemoteAsr()
    {
        lock (gate) return nowTicks() < remoteOpenUntilTicks;
    }

    internal void RecordRemoteSuccess()
    {
        lock (gate)
        {
            consecutiveRemoteFailures = 0;
            remoteOpenUntilTicks = 0;
        }
    }

    internal void RecordRemoteFailure()
    {
        lock (gate)
        {
            consecutiveRemoteFailures++;
            if (consecutiveRemoteFailures >= 2)
                remoteOpenUntilTicks = nowTicks() + (long)remoteCooldown.TotalMilliseconds;
        }
    }

    internal void ResetRemoteCircuit()
    {
        lock (gate)
        {
            consecutiveRemoteFailures = 0;
            remoteOpenUntilTicks = 0;
        }
    }

    internal AsrProgressSnapshot Snapshot()
    {
        lock (gate)
        {
            var elapsed = activeClock?.Elapsed ?? TimeSpan.Zero;
            return new AsrProgressSnapshot(phase, engineLabel, elapsed, pendingCount, droppedCount, note);
        }
    }

    /// <summary>
    /// Submits a finalized speech segment. Never spawns unbounded parallel tasks:
    /// if a segment is already running, keeps only the newest pending segment (max queue depth 1).
    /// </summary>
    internal void Submit(byte[] pcm)
    {
        int myGen;
        bool startWorker = false;
        lock (gate)
        {
            cancelling = false;
            if (running)
            {
                if (pendingPcm != null) droppedCount++;
                pendingPcm = pcm;
                pendingCount = 1;
                myGen = generation;
            }
            else
            {
                running = true;
                pendingPcm = pcm;
                pendingCount = 0;
                myGen = ++generation;
                startWorker = true;
            }
        }
        EmitStatus();
        if (startWorker) _ = DrainAsync(myGen);
    }

    /// <summary>
    /// Immediately cancels the in-flight transcription, discards any pending segment,
    /// and prevents late results from dispatching.
    /// </summary>
    internal bool CancelAll()
    {
        CancellationTokenSource? toCancel;
        bool hadWork;
        lock (gate)
        {
            hadWork = running || pendingPcm != null;
            generation++;
            pendingPcm = null;
            pendingCount = 0;
            toCancel = activeCts;
            if (hadWork)
            {
                cancelling = true;
                phase = AsrPhase.Cancelling;
            }
            else
            {
                cancelling = false;
                phase = AsrPhase.Idle;
                engineLabel = "";
                note = null;
                activeClock = null;
            }
        }
        EmitStatus();
        try { toCancel?.Cancel(); } catch (ObjectDisposedException) { }
        return hadWork;
    }

    private void UpdatePhase(int myGen, AsrPhase nextPhase, string nextEngine, string? nextNote)
    {
        lock (gate)
        {
            if (generation != myGen || cancelling) return;
            phase = nextPhase;
            engineLabel = nextEngine;
            note = nextNote;
        }
        EmitStatus();
    }

    private void EmitStatus()
    {
        try { onStatus?.Invoke(Snapshot()); }
        catch (Exception err) when (err is ObjectDisposedException or InvalidOperationException) { }
    }

    private async Task DrainAsync(int myGen)
    {
        bool wasCancelled = false;
        try
        {
            while (true)
            {
                byte[]? pcm;
                CancellationTokenSource cts;
                lock (gate)
                {
                    if (generation != myGen || pendingPcm == null)
                    {
                        wasCancelled = generation != myGen || cancelling;
                        break;
                    }
                    pcm = pendingPcm;
                    pendingPcm = null;
                    pendingCount = 0;
                    cts = new CancellationTokenSource();
                    activeCts = cts;
                    activeClock = Stopwatch.StartNew();
                    phase = AsrPhase.Transcribing;
                    engineLabel = "";
                    note = null;
                }
                EmitStatus();

                try
                {
                    string text = await transcribe(
                        pcm,
                        cts.Token,
                        (p, engine, n) => UpdatePhase(myGen, p, engine, n)).ConfigureAwait(false);
                    bool current;
                    lock (gate) current = generation == myGen && !cts.IsCancellationRequested;
                    if (current) onCompleted?.Invoke(text);
                }
                catch (OperationCanceledException)
                {
                    wasCancelled = true;
                    break;
                }
                catch (Exception err)
                {
                    bool current;
                    lock (gate) current = generation == myGen && !cts.IsCancellationRequested;
                    if (current) onError?.Invoke(err.Message);
                }
                finally
                {
                    lock (gate)
                    {
                        if (activeCts == cts) activeCts = null;
                    }
                    cts.Dispose();
                }
            }
        }
        finally
        {
            bool shouldNotifyIdle = false;
            bool notifyCancelled = false;
            int restartGen = 0;
            lock (gate)
            {
                if (pendingPcm != null && !cancelling)
                {
                    // A new Submit() raced with CancelAll() while this worker was unwinding.
                    // Hand ownership straight to a fresh DrainAsync so pending audio never strands!
                    restartGen = generation;
                }
                else if (generation == myGen || (activeCts == null && pendingPcm == null))
                {
                    running = false;
                    notifyCancelled = cancelling || wasCancelled;
                    cancelling = false;
                    pendingCount = 0;
                    phase = AsrPhase.Idle;
                    engineLabel = "";
                    note = null;
                    activeClock = null;
                    shouldNotifyIdle = true;
                }
            }
            if (restartGen != 0)
            {
                _ = DrainAsync(restartGen);
            }
            else if (shouldNotifyIdle)
            {
                EmitStatus();
                if (notifyCancelled)
                {
                    try { onCancelled?.Invoke(); }
                    catch (Exception err) when (err is ObjectDisposedException or InvalidOperationException) { }
                }
            }
        }
    }
}
