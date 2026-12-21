using System.Runtime.InteropServices;

namespace BlinkDive;

/// <summary>
/// Lock-free, deadlock-proof WinMM 16 kHz mono PCM16 voice recorder using CALLBACK_EVENT
/// and an 8-buffer ring driven exclusively on one dedicated background thread.
/// Never calls WinMM APIs from the UI thread and never acquires locks inside a WinMM callback,
/// completely eliminating UI freezes ("Not Responding") and audio frame drops.
/// </summary>
internal sealed class RemoteVoiceRecorder : IDisposable
{
    private const int SampleRate = 16000;
    private const int BufferCount = 8;
    private const int BufferMs = 80;
    private const int BufferBytes = SampleRate * 2 * BufferMs / 1000; // 2560 bytes (80ms)
    private const int MaxRecordSeconds = 20;
    private const int HangoverMs = 1100;
    private const int RemainderHangoverMs = 1800;
    private const int MinSpeechMs = 160;
    private const int InitialSilenceTimeoutMs = 10000;
    private const int PreRollBuffers = 6; // 480ms pre-roll so initial syllables are never clipped
    private const double MaxNoiseFloor = 420.0;
    private const uint WhdrDone = 0x00000001;
    private const uint CallbackEvent = 0x00050000;

    private readonly Action<int>? onLevel;
    private readonly AutoResetEvent wakeEvent = new(false);
    private readonly TaskCompletionSource<byte[]?> completed = new(TaskCreationOptions.RunContinuationsAsynchronously);

    private volatile bool submitRequested;
    private volatile bool cancelRequested;
    private volatile bool keepOpenForRemainder;
    private volatile bool heardSpeechFlag;
    private readonly object snapshotGate = new();
    private MemoryStream? activeCaptured;
    private int started;
    private int disposed;

    public RemoteVoiceRecorder(Action<int>? onLevel = null)
    {
        this.onLevel = onLevel;
    }

    internal bool HeardSpeech => heardSpeechFlag;

    /// <summary>
    /// Latest captured PCM while the utterance is still open. Safe to call from
    /// another thread; copies the buffer on demand rather than on every 80 ms chunk.
    /// </summary>
    internal byte[]? SnapshotCaptured()
    {
        lock (snapshotGate)
        {
            if (activeCaptured == null || activeCaptured.Length < 3200) return null;
            return activeCaptured.ToArray();
        }
    }

    /// <summary>
    /// After an early action starts, keep recording through a longer pause so the
    /// rest of the sentence, a correction, or "stop" can still arrive.
    /// </summary>
    internal void KeepOpenForRemainder() => keepOpenForRemainder = true;

    public Task<byte[]?> RecordUtteranceAsync(CancellationToken token)
    {
        if (Interlocked.Exchange(ref started, 1) != 0)
            throw new InvalidOperationException("Recorder already started.");

        var reg = token.Register(() =>
        {
            cancelRequested = true;
            SafeSignal();
        });
        completed.Task.ContinueWith(_ => reg.Dispose(), TaskScheduler.Default);

        var thread = new Thread(() => CaptureLoop(token))
        {
            IsBackground = true,
            Name = "BlinkDive.MicCapture",
            Priority = ThreadPriority.AboveNormal
        };
        thread.Start();
        return completed.Task;
    }

    /// <summary>
    /// Non-blocking: signals the capture thread to stop immediately and return whatever speech was captured.
    /// </summary>
    public void StopAndSubmit()
    {
        submitRequested = true;
        SafeSignal();
    }

    /// <summary>
    /// Non-blocking: signals the capture thread to cancel and clean up WinMM handles on its own thread.
    /// </summary>
    public void Dispose()
    {
        if (Interlocked.Exchange(ref disposed, 1) != 0) return;
        cancelRequested = true;
        SafeSignal();
        if (Volatile.Read(ref started) == 0)
        {
            try { wakeEvent.Dispose(); } catch (Exception) { }
        }
    }

    private void SafeSignal()
    {
        try { wakeEvent.Set(); }
        catch (ObjectDisposedException) { }
    }

    private void CaptureLoop(CancellationToken token)
    {
        IntPtr wave = IntPtr.Zero;
        var headers = new IntPtr[BufferCount];
        var dataPtrs = new IntPtr[BufferCount];
        int headerSize = Marshal.SizeOf<WaveHeader>();

        try
        {
            var format = new WaveFormat
            {
                FormatTag = 1,
                Channels = 1,
                SamplesPerSecond = SampleRate,
                BitsPerSample = 16,
                BlockAlign = 2,
                AverageBytesPerSecond = SampleRate * 2
            };

            IntPtr eventHandle = wakeEvent.SafeWaitHandle.DangerousGetHandle();
            int opened = waveInOpen(out wave, uint.MaxValue, ref format, eventHandle, IntPtr.Zero, CallbackEvent);
            if (opened != 0 || wave == IntPtr.Zero)
            {
                wave = IntPtr.Zero;
                completed.TrySetException(new InvalidOperationException("No microphone is available."));
                return;
            }

            for (int i = 0; i < BufferCount; i++)
            {
                dataPtrs[i] = Marshal.AllocHGlobal(BufferBytes);
                headers[i] = Marshal.AllocHGlobal(headerSize);
                Marshal.StructureToPtr(new WaveHeader { Data = dataPtrs[i], BufferLength = BufferBytes }, headers[i], false);
                if (waveInPrepareHeader(wave, headers[i], headerSize) != 0 ||
                    waveInAddBuffer(wave, headers[i], headerSize) != 0)
                {
                    completed.TrySetException(new InvalidOperationException("Could not prepare the microphone."));
                    return;
                }
            }

            if (waveInStart(wave) != 0)
            {
                completed.TrySetException(new InvalidOperationException("Could not start microphone capture."));
                return;
            }

            using var captured = new MemoryStream(SampleRate * 2 * 6);
            lock (snapshotGate) activeCaptured = captured;
            var preRoll = new Queue<byte[]>(PreRollBuffers + 2);
            bool heardSpeech = false;
            double noiseFloor = 65.0;
            long startTick = Environment.TickCount64;
            long speechStartTick = 0;
            long lastVoiceTick = startTick;
            bool done = false;

            while (!done && !cancelRequested && !token.IsCancellationRequested)
            {
                wakeEvent.WaitOne(60);

                if (cancelRequested || token.IsCancellationRequested)
                {
                    completed.TrySetResult(null);
                    return;
                }

                // Drain every completed ring buffer in order
                for (int i = 0; i < BufferCount; i++)
                {
                    var hdr = Marshal.PtrToStructure<WaveHeader>(headers[i]);
                    if ((hdr.Flags & WhdrDone) == 0) continue;

                    int count = (int)hdr.BytesRecorded;
                    if (count is > 0 and <= BufferBytes && hdr.Data != IntPtr.Zero)
                    {
                        var chunk = new byte[count];
                        Marshal.Copy(hdr.Data, chunk, 0, count);
                        double rms = ComputeRms16(chunk);
                        int level = ComputeMeterLevel(rms);
                        try { onLevel?.Invoke(level); }
                        catch (Exception) { }

                        long now = Environment.TickCount64;
                        double threshold = Math.Max(160.0, noiseFloor * 2.2);

                        if (!heardSpeech)
                        {
                            if (rms >= threshold)
                            {
                                heardSpeech = true;
                                heardSpeechFlag = true;
                                speechStartTick = now;
                                lastVoiceTick = now;
                                while (preRoll.Count > 0)
                                {
                                    var pre = preRoll.Dequeue();
                                    lock (snapshotGate) captured.Write(pre, 0, pre.Length);
                                }
                                lock (snapshotGate) captured.Write(chunk, 0, chunk.Length);
                            }
                            else
                            {
                                noiseFloor = Math.Min(MaxNoiseFloor, noiseFloor * 0.92 + rms * 0.08);
                                preRoll.Enqueue(chunk);
                                while (preRoll.Count > PreRollBuffers) preRoll.Dequeue();
                                if (now - startTick >= InitialSilenceTimeoutMs)
                                    done = true;
                            }
                        }
                        else
                        {
                            lock (snapshotGate) captured.Write(chunk, 0, chunk.Length);
                            if (rms >= threshold * 0.70)
                                lastVoiceTick = now;

                            bool enoughSpeech = (now - speechStartTick) >= MinSpeechMs;
                            int hangover = keepOpenForRemainder ? RemainderHangoverMs : HangoverMs;
                            bool silenceDone = (now - lastVoiceTick) >= hangover;
                            bool maxHit = (now - startTick) >= MaxRecordSeconds * 1000;
                            if ((enoughSpeech && silenceDone) || maxHit)
                                done = true;
                        }
                    }

                    if (!done && !submitRequested && !cancelRequested && !token.IsCancellationRequested)
                    {
                        hdr.Flags &= ~WhdrDone;
                        hdr.BytesRecorded = 0;
                        Marshal.StructureToPtr(hdr, headers[i], false);
                        waveInAddBuffer(wave, headers[i], headerSize);
                    }
                    else
                    {
                        break;
                    }
                }

                if (submitRequested)
                {
                    // If user pressed Stop/Mic manually before VAD tripped, include pre-roll too
                    if (!heardSpeech && preRoll.Count > 0)
                    {
                        while (preRoll.Count > 0)
                        {
                            var pre = preRoll.Dequeue();
                            lock (snapshotGate) captured.Write(pre, 0, pre.Length);
                        }
                    }
                    done = true;
                }
            }

            if (cancelRequested || token.IsCancellationRequested)
            {
                completed.TrySetResult(null);
            }
            else
            {
                byte[]? result;
                lock (snapshotGate)
                {
                    result = captured.Length >= 3200 ? captured.ToArray() : null;
                }
                completed.TrySetResult(result);
            }
        }
        catch (Exception err)
        {
            completed.TrySetException(err);
        }
        finally
        {
            lock (snapshotGate) activeCaptured = null;
            if (wave != IntPtr.Zero)
            {
                try { waveInReset(wave); } catch (Exception) { }
                for (int i = 0; i < BufferCount; i++)
                {
                    if (headers[i] != IntPtr.Zero)
                    {
                        try { waveInUnprepareHeader(wave, headers[i], headerSize); } catch (Exception) { }
                    }
                }
                try { waveInClose(wave); } catch (Exception) { }
            }
            for (int i = 0; i < BufferCount; i++)
            {
                if (headers[i] != IntPtr.Zero) Marshal.FreeHGlobal(headers[i]);
                if (dataPtrs[i] != IntPtr.Zero) Marshal.FreeHGlobal(dataPtrs[i]);
            }
            try { wakeEvent.Dispose(); } catch (Exception) { }
        }
    }

    internal static double ComputeRms16(byte[] pcm16)
    {
        int samples = pcm16.Length / 2;
        if (samples == 0) return 0;
        double sum = 0;
        for (int i = 0; i < samples; i++)
        {
            short s = (short)(pcm16[i * 2] | (pcm16[i * 2 + 1] << 8));
            sum += s * (double)s;
        }
        return Math.Sqrt(sum / samples);
    }

    /// <summary>
    /// Smooth perceptual dBFS level (-50 dB .. 0 dB -> 0 .. 100) for the live waveform bars.
    /// </summary>
    internal static int ComputeMeterLevel(double rms16)
    {
        if (rms16 <= 1.0) return 0;
        double normalized = rms16 / 32768.0;
        double db = 20.0 * Math.Log10(normalized);
        double scaled = Math.Clamp((db + 50.0) / 50.0, 0.0, 1.0);
        return (int)Math.Round(scaled * 100.0);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WaveFormat
    {
        public ushort FormatTag;
        public ushort Channels;
        public uint SamplesPerSecond;
        public uint AverageBytesPerSecond;
        public ushort BlockAlign;
        public ushort BitsPerSample;
        public ushort ExtraSize;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WaveHeader
    {
        public IntPtr Data;
        public uint BufferLength;
        public uint BytesRecorded;
        public IntPtr User;
        public uint Flags;
        public uint Loops;
        public IntPtr Next;
        public IntPtr Reserved;
    }

    [DllImport("winmm.dll")] private static extern int waveInOpen(out IntPtr handle, uint device, ref WaveFormat format, IntPtr callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")] private static extern int waveInPrepareHeader(IntPtr handle, IntPtr header, int size);
    [DllImport("winmm.dll")] private static extern int waveInAddBuffer(IntPtr handle, IntPtr header, int size);
    [DllImport("winmm.dll")] private static extern int waveInStart(IntPtr handle);
    [DllImport("winmm.dll")] private static extern int waveInReset(IntPtr handle);
    [DllImport("winmm.dll")] private static extern int waveInUnprepareHeader(IntPtr handle, IntPtr header, int size);
    [DllImport("winmm.dll")] private static extern int waveInClose(IntPtr handle);
}
