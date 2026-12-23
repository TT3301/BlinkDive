using System.Net;
using System.Net.Http;
using System.Text;
using Xunit;

namespace BlinkDive.Tests;

public class RemoteAsrTests
{
    private sealed class LanguageRejectingHandler : HttpMessageHandler
    {
        public int Calls { get; private set; }
        public List<bool> SentLanguageField { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Calls++;
            string body = await request.Content!.ReadAsStringAsync(cancellationToken);
            bool hasLang = body.Contains("name=\"language\"", StringComparison.Ordinal) ||
                           body.Contains("name=language", StringComparison.Ordinal);
            SentLanguageField.Add(hasLang);

            if (hasLang)
            {
                return new HttpResponseMessage(HttpStatusCode.InternalServerError)
                {
                    Content = new StringContent(
                        """{"detail":"ValueError: Unsupported language: Zh. Supported: ['Chinese', 'English']"}""",
                        Encoding.UTF8,
                        "application/json")
                };
            }
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("""{"text":"你好世界"}""", Encoding.UTF8, "application/json")
            };
        }
    }

    private sealed class FailingHandler(HttpStatusCode status, string body) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(new HttpResponseMessage(status)
            {
                Content = new StringContent(body, Encoding.UTF8, "application/json")
            });
    }

    [Fact]
    public async Task RetriesWithoutLanguageOnUnsupportedLanguageHttp500AndCachesEndpoint()
    {
        RemoteAsr.ResetLanguageCompatibilityCache();
        try
        {
            var handler = new LanguageRejectingHandler();
            using var http = new HttpClient(handler);
            var asr = new RemoteAsr("http://127.0.0.1:49999/v1/audio/transcriptions", "Qwen/Qwen3-ASR-1.7B", "tok", http);
            byte[] wav = RemoteAsr.WrapPcm16ToWav(new byte[3200], 16000);

            string first = await asr.TranscribeWavAsync(wav, language: "zh", CancellationToken.None);
            Assert.Equal("你好世界", first);
            Assert.Equal(2, handler.Calls);
            Assert.Equal([true, false], handler.SentLanguageField);

            // Second utterance skips sending language immediately (no wasted HTTP 500 round-trip!)
            string second = await asr.TranscribeWavAsync(wav, language: "zh", CancellationToken.None);
            Assert.Equal("你好世界", second);
            Assert.Equal(3, handler.Calls);
            Assert.Equal([true, false, false], handler.SentLanguageField);
        }
        finally
        {
            RemoteAsr.ResetLanguageCompatibilityCache();
        }
    }

    [Fact]
    public async Task SurfacesSanitizedServerErrorDetailOnHttp500()
    {
        using var http = new HttpClient(new FailingHandler(
            HttpStatusCode.InternalServerError,
            """{"detail":"CUDA out of memory\nwhile decoding"}"""));
        var asr = new RemoteAsr("http://127.0.0.1:49998/v1/audio/transcriptions", "whisper-1", null, http);
        byte[] wav = RemoteAsr.WrapPcm16ToWav(new byte[3200], 16000);

        var err = await Assert.ThrowsAsync<InvalidOperationException>(() =>
            asr.TranscribeWavAsync(wav, language: null, CancellationToken.None));
        Assert.Contains("HTTP 500", err.Message);
        Assert.Contains("CUDA out of memory while decoding", err.Message);
    }

    [Fact]
    public void ExtractErrorDetailSanitizesAndBoundsMessages()
    {
        string detail = RemoteAsr.ExtractErrorDetail("""{"error":{"message":"line1\r\n\tline2"}}""");
        Assert.Equal("line1 line2", detail);
        string longDetail = RemoteAsr.ExtractErrorDetail(new string('x', 500));
        Assert.Equal(200, longDetail.Length);
    }
}
