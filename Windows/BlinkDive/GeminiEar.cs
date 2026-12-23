using System;
using System.Collections.Generic;
using System.IO;
using System.Net.WebSockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace BlinkDive;

/// <summary>
/// One microphone capture for Gemini Live. The capture callback only copies
/// samples. It does not wait on the socket.
/// </summary>
internal sealed class GeminiEar : IDisposable
{
    const int BufferBytes = 3200;
    readonly object gate = new();
    readonly ContinuousPcmQueue audio = new(8);
    ClientWebSocket? socket;
    IntPtr wave = IntPtr.Zero;
    IntPtr firstHeader;
    IntPtr secondHeader;
    IntPtr firstData;
    IntPtr secondData;
    WaveInProc? callback;
    readonly CancellationTokenSource lifetime = new();
    readonly TaskCompletionSource setupReady = new(TaskCreationOptions.RunContinuationsAsynchronously);
    int disposed;
    int failed;

    internal bool IsFailed => Volatile.Read(ref failed) != 0;
    internal event Action<IReadOnlyList<GeminiMessage>>? Received;
    internal event Action<string>? Failed;

    internal async Task Start(string apiKey, CancellationToken token)
    {
        if (string.IsNullOrEmpty(apiKey)) throw new InvalidOperationException(
            "Enter a Gemini API key in Settings, or choose BlinkDive Live.");
        var format = new WaveFormat
        {
            FormatTag = 1, Channels = 1, SamplesPerSecond = 16000,
            BitsPerSample = 16, BlockAlign = 2, AverageBytesPerSecond = 32000
        };
        try
        {
            callback = OnWave;
            int opened = waveInOpen(out wave, uint.MaxValue, ref format, callback, IntPtr.Zero, 0x00030000);
            if (opened != 0)
            {
                wave = IntPtr.Zero;
                throw new InvalidOperationException("No microphone is available for Gemini Live.");
            }
            firstData = Marshal.AllocHGlobal(BufferBytes);
            secondData = Marshal.AllocHGlobal(BufferBytes);
            firstHeader = Prepare(wave, firstData);
            secondHeader = Prepare(wave, secondData);
            socket = new ClientWebSocket();
            socket.Options.SetRequestHeader("x-goog-api-key", apiKey);
            var address = new Uri("wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent");
            await socket.ConnectAsync(address, token);
            var setup = Encoding.UTF8.GetBytes(GeminiLive.Setup());
            await socket.SendAsync(setup, WebSocketMessageType.Text, true, token);
            _ = Receive(socket, lifetime.Token);
            await setupReady.Task.WaitAsync(token);
            token.ThrowIfCancellationRequested();
            // Start capturing only after setup is accepted. Nothing said during
            // connection setup can be queued and transmitted afterwards.
            if (disposed != 0 || failed != 0 || waveInStart(wave) != 0)
                throw new InvalidOperationException();
            _ = Pump(socket, lifetime.Token);
        }
        catch (Exception)
        {
            Dispose();
            throw new InvalidOperationException("Gemini Live is unavailable. Choose BlinkDive Live to continue on this PC.");
        }
    }

    private void Fail(string? message = null)
    {
        if (Volatile.Read(ref disposed) != 0 || Interlocked.Exchange(ref failed, 1) != 0) return;
        setupReady.TrySetCanceled();
        Failed?.Invoke(message ?? "Gemini Live disconnected. Check the window before trying again.");
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref disposed, 1) != 0) return;
        setupReady.TrySetCanceled();
        lifetime.Cancel();
        lifetime.Dispose();
        lock (gate) audio.Clear();
        try { socket?.Abort(); } catch (Exception) { }
        socket?.Dispose();
        if (wave != IntPtr.Zero)
        {
            waveInReset(wave);
            int size = Marshal.SizeOf<WaveHeader>();
            if (firstHeader != IntPtr.Zero) waveInUnprepareHeader(wave, firstHeader, size);
            if (secondHeader != IntPtr.Zero) waveInUnprepareHeader(wave, secondHeader, size);
            waveInClose(wave);
            wave = IntPtr.Zero;
        }
        Free(firstHeader, firstData);
        Free(secondHeader, secondData);
    }

    async Task Pump(ClientWebSocket current, CancellationToken token)
    {
        while (!token.IsCancellationRequested && !IsFailed && current.State == WebSocketState.Open)
        {
            byte[]? chunk = null;
            lock (gate)
            {
                if (disposed != 0 || audio.Failed) return;
                audio.TryTake(out chunk);
            }
            if (chunk == null)
            {
                try { await Task.Delay(20, token).ConfigureAwait(false); }
                catch (OperationCanceledException) { return; }
                continue;
            }
            try
            {
                if (UserTakeover.Paused) continue;
                var payload = Encoding.UTF8.GetBytes(GeminiLive.AudioFrame(chunk));
                if (Volatile.Read(ref disposed) != 0 || IsFailed || token.IsCancellationRequested) return;
                await current.SendAsync(payload, WebSocketMessageType.Text, true, token).ConfigureAwait(false);
            }
            catch (Exception) { Fail(); return; }
        }
    }

    async Task Receive(ClientWebSocket current, CancellationToken token)
    {
        var buffer = new byte[8192];
        using var message = new MemoryStream();
        try
        {
            while (current.State == WebSocketState.Open)
            {
                var part = await current.ReceiveAsync(buffer, token).ConfigureAwait(false);
                if (part.MessageType == WebSocketMessageType.Close || message.Length + part.Count > 2 * 1024 * 1024) break;
                message.Write(buffer, 0, part.Count);
                if (!part.EndOfMessage) continue;
                var decoded = GeminiLive.Decode(message.ToArray());
                message.SetLength(0);
                if (IsFailed || Volatile.Read(ref disposed) != 0 || token.IsCancellationRequested) return;
                if (decoded.Exists(item => item.Type == GeminiMessageKind.Setup))
                    setupReady.TrySetResult();
                if (decoded.Exists(item => item.Type is GeminiMessageKind.Input or GeminiMessageKind.Turn
                    or GeminiMessageKind.GoAway or GeminiMessageKind.Interrupted))
                    Received?.Invoke(decoded);
            }
        }
        catch (Exception) { Fail(); return; }
        // A graceful remote close also ends dictation. Do not leave a live mic
        // attached to a closed socket.
        Fail();
    }

    void OnWave(IntPtr handle, uint message, IntPtr instance, IntPtr header, IntPtr reserved)
    {
        if (message != 0x3C0 || header == IntPtr.Zero) return;
        bool uploadGap = false;
        lock (gate)
        {
            if (disposed != 0 || IsFailed || audio.Failed) return;
            var info = Marshal.PtrToStructure<WaveHeader>(header);
            int count = (int)info.BytesRecorded;
            if (count is > 0 and <= BufferBytes && info.Data != IntPtr.Zero)
            {
                var copy = new byte[count];
                Marshal.Copy(info.Data, copy, 0, count);
                uploadGap = !audio.Push(copy);
            }
        }
        if (uploadGap)
        {
            Fail("Gemini Live lost audio while sending. Repeat the full command.");
            return;
        }
        // WinMM does not allow reentering wave APIs from the capture callback.
        // Serialize requeue against teardown before releasing the header.
        ThreadPool.QueueUserWorkItem(_ =>
        {
            lock (gate)
            {
                if (disposed == 0 && !IsFailed && !audio.Failed &&
                    waveInAddBuffer(handle, header, Marshal.SizeOf<WaveHeader>()) != 0)
                    Fail();
            }
        });
    }

    static IntPtr Prepare(IntPtr handle, IntPtr data)
    {
        int size = Marshal.SizeOf<WaveHeader>();
        IntPtr header = Marshal.AllocHGlobal(size);
        Marshal.StructureToPtr(new WaveHeader { Data = data, BufferLength = BufferBytes }, header, false);
        if (waveInPrepareHeader(handle, header, size) == 0)
        {
            if (waveInAddBuffer(handle, header, size) == 0) return header;
            waveInUnprepareHeader(handle, header, size);
        }
        Marshal.FreeHGlobal(header);
        throw new InvalidOperationException("Could not prepare the microphone. Try BlinkDive Live.");
    }

    static void Free(IntPtr header, IntPtr data)
    {
        if (header != IntPtr.Zero) Marshal.FreeHGlobal(header);
        if (data != IntPtr.Zero) Marshal.FreeHGlobal(data);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct WaveFormat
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
    struct WaveHeader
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

    delegate void WaveInProc(IntPtr handle, uint message, IntPtr instance, IntPtr header, IntPtr reserved);

    [DllImport("winmm.dll")] static extern int waveInOpen(out IntPtr handle, uint device, ref WaveFormat format, WaveInProc callback, IntPtr instance, uint flags);
    [DllImport("winmm.dll")] static extern int waveInPrepareHeader(IntPtr handle, IntPtr header, int size);
    [DllImport("winmm.dll")] static extern int waveInAddBuffer(IntPtr handle, IntPtr header, int size);
    [DllImport("winmm.dll")] static extern int waveInStart(IntPtr handle);
    [DllImport("winmm.dll")] static extern int waveInReset(IntPtr handle);
    [DllImport("winmm.dll")] static extern int waveInUnprepareHeader(IntPtr handle, IntPtr header, int size);
    [DllImport("winmm.dll")] static extern int waveInClose(IntPtr handle);
}
