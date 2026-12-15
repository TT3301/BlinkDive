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
    readonly Queue<byte[]> audio = new();
    ClientWebSocket? socket;
    IntPtr wave = IntPtr.Zero;
    IntPtr firstHeader;
    IntPtr secondHeader;
    IntPtr firstData;
    IntPtr secondData;
    WaveInProc? callback;
    CancellationTokenSource? send;
    bool ready;
    int disposed;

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
        callback = OnWave;
        int opened = waveInOpen(out wave, uint.MaxValue, ref format, callback, IntPtr.Zero, 0x00030000);
        if (opened != 0) throw new InvalidOperationException(
            "No microphone is available for Gemini Live. Choose BlinkDive Live to continue on this PC.");
        firstData = Marshal.AllocHGlobal(BufferBytes);
        secondData = Marshal.AllocHGlobal(BufferBytes);
        firstHeader = Prepare(wave, firstData);
        secondHeader = Prepare(wave, secondData);
        if (waveInStart(wave) != 0) throw new InvalidOperationException(
            "No microphone is available for Gemini Live. Choose BlinkDive Live to continue on this PC.");

        socket = new ClientWebSocket();
        socket.Options.SetRequestHeader("x-goog-api-key", apiKey);
        var address = new Uri("wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=" + apiKey);
        try
        {
            await socket.ConnectAsync(address, token);
            var setup = Encoding.UTF8.GetBytes(GeminiLive.Setup());
            await socket.SendAsync(setup, WebSocketMessageType.Text, true, token);
        }
        catch (Exception)
        {
            Dispose();
            throw new InvalidOperationException("Gemini Live is unavailable. Choose BlinkDive Live to continue on this PC.");
        }
        send = new CancellationTokenSource();
        _ = Pump(socket, send.Token);
        _ = Receive(socket, token);
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref disposed, 1) != 0) return;
        send?.Cancel();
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
        while (!token.IsCancellationRequested && current.State == WebSocketState.Open)
        {
            byte[]? chunk = null;
            bool sendNow = false;
            lock (gate)
            {
                sendNow = ready && audio.Count > 0;
                if (sendNow) chunk = audio.Dequeue();
            }
            if (chunk == null)
            {
                try { await Task.Delay(20, token); }
                catch (OperationCanceledException) { return; }
                continue;
            }
            try
            {
                var payload = Encoding.UTF8.GetBytes(GeminiLive.AudioFrame(chunk));
                await current.SendAsync(payload, WebSocketMessageType.Text, true, token);
            }
            catch (Exception) { return; }
        }
    }

    async Task Receive(ClientWebSocket current, CancellationToken token)
    {
        var buffer = new byte[8192];
        var message = new MemoryStream();
        try
        {
            while (current.State == WebSocketState.Open)
            {
                var part = await current.ReceiveAsync(buffer, token);
                if (part.MessageType == WebSocketMessageType.Close) break;
                message.Write(buffer, 0, part.Count);
                if (!part.EndOfMessage) continue;
                var decoded = GeminiLive.Decode(message.ToArray());
                message.SetLength(0);
                if (decoded.Exists(item => item.Type == GeminiMessageKind.Setup))
                    lock (gate) ready = true;
                Received?.Invoke(decoded);
            }
        }
        catch (Exception) when (!token.IsCancellationRequested && disposed == 0)
        {
            Failed?.Invoke("Gemini Live disconnected. Check the window before trying again.");
        }
    }

    void OnWave(IntPtr handle, uint message, IntPtr instance, IntPtr header, IntPtr reserved)
    {
        if (message != 0x3C0 || header == IntPtr.Zero || disposed != 0) return;
        var info = Marshal.PtrToStructure<WaveHeader>(header);
        int count = (int)info.BytesRecorded;
        if (count > 0 && info.Data != IntPtr.Zero)
        {
            var copy = new byte[count];
            Marshal.Copy(info.Data, copy, 0, count);
            lock (gate)
            {
                if (audio.Count == 8) audio.Dequeue();
                audio.Enqueue(copy);
            }
        }
        waveInAddBuffer(handle, header, Marshal.SizeOf<WaveHeader>());
    }

    static IntPtr Prepare(IntPtr handle, IntPtr data)
    {
        int size = Marshal.SizeOf<WaveHeader>();
        IntPtr header = Marshal.AllocHGlobal(size);
        Marshal.StructureToPtr(new WaveHeader { Data = data, BufferLength = BufferBytes }, header, false);
        waveInPrepareHeader(handle, header, size);
        waveInAddBuffer(handle, header, size);
        return header;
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
