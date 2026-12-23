using System.Runtime.InteropServices;

namespace BlinkDive;

/// <summary>
/// Always-open, full-duplex WinMM 16 kHz mono PCM16 microphone stream.
/// Unlike single-shot recorders, this keeps the hardware mic handle OPEN while
/// BlinkDive thinks, executes desktop actions, and asks clarifying questions —
/// enabling true human-like speak-while-acting, live interruption/correction,
/// and instant answers without ever pressing Ctrl+D again.
/// </summary>
internal sealed class LiveMicStream : IDisposable
{
    private const int SampleRate = 16000;
    private const int BufferCount = 8;
    private const int BufferMs = 80;
    private const int BufferBytes = SampleRate * 2 * BufferMs / 1000; // 2560 bytes
    private const int PreRollBuffers = 6; // 480 ms pre-roll
    private const int EndSilenceMs = 950;
    private const int MinSpeechMs = 160;
    private const int MaxSegmentMs = 20_000;
    private const int PartialEmitMs = 450;
    private const double MaxNoiseFloor = 260.0;
    private const uint WhdrDone = 0x00000001;
    private const uint CallbackEvent = 0x00050000;

    private readonly Action<int>? onLevel;
    private readonly Action<byte[]>? onPartialPcm;
    private readonly Action<byte[]>? onSegmentFinalized;
    private readonly Action<string>? onError;
    private readonly AutoResetEvent wakeEvent = new(false);

    private volatile bool running;
    private volatile bool echoMuted;
    private volatile bool speechActive;
    private int disposed;
    private Thread? thread;

    public bool IsRunning => running;
    public bool IsSpeechActive => speechActive;

    public LiveMicStream(
        Action<int>? onLevel,
        Action<byte[]>? onPartialPcm,
        Action<byte[]>? onSegmentFinalized,
        Action<string>? onError = null)
    {
        this.onLevel = onLevel;
        this.onPartialPcm = onPartialPcm;
        this.onSegmentFinalized = onSegmentFinalized;
        this.onError = onError;
    }

    public void SetEchoMuted(bool muted) => echoMuted = muted;

    public void Start()
    {
        if (running || disposed != 0) return;
        running = true;
        thread = new Thread(CaptureLoop)
        {
            IsBackground = true,
            Name = "BlinkDive.LiveMicStream",
            Priority = ThreadPriority.AboveNormal
        };
        thread.Start();
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref disposed, 1) != 0) return;
        running = false;
        try { wakeEvent.Set(); } catch (ObjectDisposedException) { }
    }

    private void CaptureLoop()
    {
        if (!running)
        {
            try { wakeEvent.Dispose(); } catch (Exception) { }
            return;
        }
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
                onError?.Invoke("No microphone is available.");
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
                    onError?.Invoke("Could not prepare the microphone.");
                    return;
                }
            }

            if (waveInStart(wave) != 0)
            {
                onError?.Invoke("Could not start microphone capture.");
                return;
            }
            StartupLog.Write("voice", "LiveMicStream opened and capturing 16kHz PCM16.");

            using var segment = new MemoryStream(SampleRate * 2 * 6);
            var preRoll = new Queue<byte[]>(PreRollBuffers + 2);
            bool inSpeech = false;
            double noiseFloor = 60.0;
            double segmentPeakRms = 0;
            long speechStartTick = 0;
            long lastVoiceTick = 0;
            long lastPartialTick = 0;

            while (running)
            {
                wakeEvent.WaitOne(60);
                if (!running) break;

                for (int i = 0; i < BufferCount && running; i++)
                {
                    var hdr = Marshal.PtrToStructure<WaveHeader>(headers[i]);
                    if ((hdr.Flags & WhdrDone) == 0) continue;

                    int count = (int)hdr.BytesRecorded;
                    if (count is > 0 and <= BufferBytes && hdr.Data != IntPtr.Zero)
                    {
                        var chunk = new byte[count];
                        Marshal.Copy(hdr.Data, chunk, 0, count);

                        if (echoMuted)
                        {
                            // Keep hardware mic open during TTS playback, just ignore audio so we don't transcribe ourselves.
                            inSpeech = false;
                            speechActive = false;
                            segment.SetLength(0);
                            preRoll.Clear();
                            try { onLevel?.Invoke(0); } catch (Exception) { }
                        }
                        else
                        {
                            double rms = RemoteVoiceRecorder.ComputeRms16(chunk);
                            int level = RemoteVoiceRecorder.ComputeMeterLevel(rms);
                            try { onLevel?.Invoke(level); } catch (Exception) { }

                            long now = Environment.TickCount64;
                            double startThreshold = Math.Max(140.0, noiseFloor * 2.1);
                            double keepThreshold = Math.Max(120.0, noiseFloor * 1.65);

                            if (!inSpeech)
                            {
                                if (rms >= startThreshold)
                                {
                                    inSpeech = true;
                                    speechActive = true;
                                    speechStartTick = now;
                                    lastVoiceTick = now;
                                    lastPartialTick = now;
                                    segmentPeakRms = rms;
                                    segment.SetLength(0);
                                    while (preRoll.Count > 0)
                                    {
                                        var pre = preRoll.Dequeue();
                                        segment.Write(pre, 0, pre.Length);
                                    }
                                    segment.Write(chunk, 0, chunk.Length);
                                }
                                else
                                {
                                    noiseFloor = Math.Min(MaxNoiseFloor, noiseFloor * 0.92 + rms * 0.08);
                                    preRoll.Enqueue(chunk);
                                    while (preRoll.Count > PreRollBuffers) preRoll.Dequeue();
                                }
                            }
                            else
                            {
                                segment.Write(chunk, 0, chunk.Length);
                                if (rms > segmentPeakRms) segmentPeakRms = rms;
                                if (rms >= keepThreshold)
                                    lastVoiceTick = now;

                                if (now - lastPartialTick >= PartialEmitMs && segment.Length >= 8000)
                                {
                                    lastPartialTick = now;
                                    byte[] snap = segment.ToArray();
                                    try { onPartialPcm?.Invoke(snap); } catch (Exception) { }
                                }

                                bool enoughSpeech = (now - speechStartTick) >= MinSpeechMs;
                                bool silenceEnded = (now - lastVoiceTick) >= EndSilenceMs;
                                bool hitMax = (now - speechStartTick) >= MaxSegmentMs;
                                if ((enoughSpeech && silenceEnded) || hitMax)
                                {
                                    byte[] finalized = segment.ToArray();
                                    long durMs = now - speechStartTick;
                                    double peak = segmentPeakRms;
                                    inSpeech = false;
                                    speechActive = false;
                                    segmentPeakRms = 0;
                                    segment.SetLength(0);
                                    preRoll.Clear();
                                    if (finalized.Length >= 3200)
                                    {
                                        StartupLog.Write("voice", $"segment_finalized bytes={finalized.Length} durMs={durMs} peakRms={peak:F0} noiseFloor={noiseFloor:F0}");
                                        try { onSegmentFinalized?.Invoke(finalized); } catch (Exception) { }
                                    }
                                }
                            }
                        }
                    }

                    if (running)
                    {
                        hdr.Flags &= ~WhdrDone;
                        hdr.BytesRecorded = 0;
                        Marshal.StructureToPtr(hdr, headers[i], false);
                        waveInAddBuffer(wave, headers[i], headerSize);
                    }
                }
            }
        }
        catch (Exception err)
        {
            if (running)
                onError?.Invoke(err.Message);
        }
        finally
        {
            running = false;
            speechActive = false;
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

    [StructLayout(LayoutKind.Sequential)]
    private struct WaveFormat
    {
        public short FormatTag;
        public short Channels;
        public int SamplesPerSecond;
        public int AverageBytesPerSecond;
        public short BlockAlign;
        public short BitsPerSample;
        public short ExtraSize;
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

    [DllImport("winmm.dll")]
    private static extern int waveInOpen(out IntPtr handle, uint deviceId, ref WaveFormat format, IntPtr callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")]
    private static extern int waveInPrepareHeader(IntPtr handle, IntPtr header, int size);
    [DllImport("winmm.dll")]
    private static extern int waveInUnprepareHeader(IntPtr handle, IntPtr header, int size);
    [DllImport("winmm.dll")]
    private static extern int waveInAddBuffer(IntPtr handle, IntPtr header, int size);
    [DllImport("winmm.dll")]
    private static extern int waveInStart(IntPtr handle);
    [DllImport("winmm.dll")]
    private static extern int waveInReset(IntPtr handle);
    [DllImport("winmm.dll")]
    private static extern int waveInClose(IntPtr handle);
}
