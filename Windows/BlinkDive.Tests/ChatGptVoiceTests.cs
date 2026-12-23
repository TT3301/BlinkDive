using System.Net;
using System.Net.Http;
using System.Text;
using Xunit;

namespace BlinkDive.Tests;

public class ChatGptVoiceTests
{
    private sealed class CapturingHandler(Func<HttpRequestMessage, int, Task<HttpResponseMessage>> respond) : HttpMessageHandler
    {
        public int Calls { get; private set; }
        public List<string> Bodies { get; } = [];
        public List<string?> ContentTypes { get; } = [];
        public List<string?> AcceptHeaders { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            int call = ++Calls;
            ContentTypes.Add(request.Content?.Headers.ContentType?.ToString());
            AcceptHeaders.Add(request.Headers.Accept.ToString());
            Bodies.Add(request.Content != null ? await request.Content.ReadAsStringAsync(cancellationToken) : "");
            return await respond(request, call);
        }
    }

    [Fact]
    public async Task TranscribeUsesQuotedRfcMultipartAndParsesText()
    {
        var handler = new CapturingHandler((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new StringContent("""{"text":"  打開 Chrome  "}""", Encoding.UTF8, "application/json")
        }));
        using var client = new HttpClient(handler);
        var session = new ChatGptSession("tok", "ref", DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 3600, "acc-1", "a@b.com");
        byte[] wav = RemoteAsr.WrapPcm16ToWav(new byte[3200], 16000);

        string text = await ChatGPTAccount.SendTranscribeAsync(session, wav, CancellationToken.None, client, "https://chatgpt.com/backend-api/transcribe");
        Assert.Equal("打開 Chrome", text);
        Assert.Contains("multipart/form-data; boundary=BlinkDive", handler.ContentTypes[0]);
        Assert.Contains("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"", handler.Bodies[0]);
        Assert.DoesNotContain("filename*=", handler.Bodies[0]);
        Assert.Contains("Content-Type: audio/wav", handler.Bodies[0]);
        Assert.Contains("application/json", handler.AcceptHeaders[0]);
    }

    [Fact]
    public async Task Forbidden403SurfacesServerDetailInsteadOfSessionExpired()
    {
        var handler = new CapturingHandler((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.Forbidden)
        {
            Content = new StringContent("""{"detail":"Voice transcription not enabled for this workspace"}""", Encoding.UTF8, "application/json")
        }));
        using var client = new HttpClient(handler);
        var session = new ChatGptSession("tok", "ref", DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 3600, "acc-1", "a@b.com");
        byte[] wav = RemoteAsr.WrapPcm16ToWav(new byte[3200], 16000);

        var err = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            ChatGPTAccount.SendTranscribeAsync(session, wav, CancellationToken.None, client, "https://chatgpt.com/backend-api/transcribe"));
        Assert.Contains("HTTP 403", err.Message);
        Assert.Contains("not enabled for this workspace", err.Message);
    }

    [Fact]
    public async Task Unauthorized401ThrowsUnauthorizedAccessExceptionForTokenRefresh()
    {
        var handler = new CapturingHandler((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.Unauthorized)));
        using var client = new HttpClient(handler);
        var session = new ChatGptSession("tok", "ref", DateTimeOffset.UtcNow.ToUnixTimeSeconds() + 3600, null, null);
        byte[] wav = RemoteAsr.WrapPcm16ToWav(new byte[3200], 16000);

        await Assert.ThrowsAsync<UnauthorizedAccessException>(() =>
            ChatGPTAccount.SendTranscribeAsync(session, wav, CancellationToken.None, client, "https://chatgpt.com/backend-api/transcribe"));
    }
}
