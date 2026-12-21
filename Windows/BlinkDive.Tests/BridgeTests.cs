using System.Net;
using System.Net.Http;
using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text.Json;
using Xunit;

namespace BlinkDive.Tests;

public class BridgeTests
{
    [Theory]
    [InlineData("10.0.0.1", true)]
    [InlineData("172.31.255.254", true)]
    [InlineData("192.168.1.2", true)]
    [InlineData("172.32.0.1", false)]
    [InlineData("127.0.0.1", false)]
    [InlineData("::1", false)]
    [InlineData("8.8.8.8", false)]
    public void OnlyPrivateIPv4(string host, bool allowed) =>
        Assert.Equal(allowed, PhoneBridge.Private(IPAddress.Parse(host)));

    [Fact]
    public async Task PinnedSessionAcceptsQuestionsAndOnlyOffersCommands()
    {
        var host = PhoneBridge.Addresses().First();
        string? offer = null;
        CommandReceipt? receipt = null;
        await using var bridge = new PhoneBridge(host,
            (question, previous, _) => Task.FromResult<string?>(previous?.Answer + question),
            (command, request, _) =>
            {
                if (offer != null) return Task.FromResult(false);
                receipt = request;
                offer = command;
                return Task.FromResult(true);
            });
        await bridge.StartAsync();
        using var qr = JsonDocument.Parse(bridge.PairingCode);
        var fields = qr.RootElement;
        Assert.Equal(1, fields.GetProperty("v").GetInt32());
        Assert.Equal(host.ToString(), fields.GetProperty("host").GetString());
        var token = fields.GetProperty("token").GetString()!;
        Assert.True(token.Length == 43);
        var pin = fields.GetProperty("sha256").GetString();
        var uri = new Uri($"https://{host}:{fields.GetProperty("port").GetInt32()}");
        using var client = new HttpClient(new HttpClientHandler
        {
            UseProxy = false,
            AllowAutoRedirect = false,
            ServerCertificateCustomValidationCallback = (_, cert, _, _) =>
                cert?.GetCertHashString(HashAlgorithmName.SHA256).ToLowerInvariant() == pin
        }) { BaseAddress = uri };
        var command = new { command = "Click Save" };
        var unauthorized = await client.PostAsJsonAsync("/v1/desktop", command);
        Assert.Equal(HttpStatusCode.Unauthorized, unauthorized.StatusCode);
        Assert.True(unauthorized.Headers.ConnectionClose);
        Assert.Null(offer);
        Assert.Equal(HttpStatusCode.Unauthorized, (await client.PostAsJsonAsync("/v1/status", new { })).StatusCode);
        client.DefaultRequestHeaders.Authorization = new("Bearer", token);
        var status = await client.PostAsJsonAsync("/v1/status", new { });
        Assert.Equal("Ready", (await status.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("answer").GetString());
        Assert.Null(offer);
        var question = new { question = "Zoë", previous = new { question = "First?", answer = "Hi " } };
        var response = await client.PostAsJsonAsync("/v1/ask", question);
        Assert.Equal("Hi Zoë", (await response.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("answer").GetString());
        foreach (var invalid in new object[] {
            new { question = new string('a', 1999) + "🌊" },
            new { question = "Next", previous = new { question = "?", answer = new string('a', 4001) } },
            new { question = 123 }, new { question = " " }
        })
            Assert.Equal(HttpStatusCode.BadRequest, (await client.PostAsJsonAsync("/v1/ask", invalid)).StatusCode);
        var tooLong = await client.PostAsJsonAsync("/v1/desktop", new { command = new string('x', 501) });
        Assert.Equal(HttpStatusCode.BadRequest, tooLong.StatusCode);
        Assert.Null(offer);
        var sent = await client.PostAsJsonAsync("/v1/desktop", command);
        Assert.Equal(HttpStatusCode.OK, sent.StatusCode);
        var receiptId = (await sent.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("receiptId").GetGuid();
        Assert.NotNull(receipt);
        Assert.Equal(receipt.Id, receiptId);
        async Task<string?> ReadStatus()
        {
            var result = await client.PostAsJsonAsync("/v1/desktop/status", new { receiptId });
            return (await result.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("answer").GetString();
        }
        Assert.Equal("pending", await ReadStatus());
        Assert.Equal(HttpStatusCode.NotFound, (await client.PostAsJsonAsync("/v1/desktop/status",
            new { receiptId = Guid.NewGuid() })).StatusCode);
        Assert.Equal(command.command, offer);
        var nextCommand = new { command = "Type hello " };
        Assert.Equal(HttpStatusCode.Conflict, (await client.PostAsJsonAsync("/v1/desktop", nextCommand)).StatusCode);
        Assert.Equal(command.command, offer);
        receipt.Status = CommandStatus.Running;
        Assert.Equal("running", await ReadStatus());
        receipt.Status = CommandStatus.Completed;
        offer = null;
        Assert.Equal(HttpStatusCode.OK, (await client.PostAsJsonAsync("/v1/desktop", nextCommand)).StatusCode);
        Assert.Equal(nextCommand.command, offer);
        Assert.Equal("completed", await ReadStatus());

        await using var replacement = new PhoneBridge(host, (_, _, _) => Task.FromResult<string?>(null),
            (_, _, _) => Task.FromResult(false));
        await replacement.StartAsync();
        using var next = JsonDocument.Parse(replacement.PairingCode);
        var nextUri = new Uri($"https://{host}:{next.RootElement.GetProperty("port").GetInt32()}/v1/ask");
        await Assert.ThrowsAsync<HttpRequestException>(() => client.PostAsJsonAsync(nextUri, question));
        pin = next.RootElement.GetProperty("sha256").GetString();
        Assert.Equal(HttpStatusCode.Unauthorized, (await client.PostAsJsonAsync(nextUri, question)).StatusCode);
        client.DefaultRequestHeaders.Authorization = new("Bearer", next.RootElement.GetProperty("token").GetString());
        Assert.Equal(HttpStatusCode.ServiceUnavailable, (await client.PostAsJsonAsync(nextUri, question)).StatusCode);
    }

    [Fact]
    public async Task ScreenAndTouchEndpointsRequireAuthAndValidateCoordinates()
    {
        var host = PhoneBridge.Addresses().First();
        RemoteTouchCommand? receivedTouch = null;
        await using var bridge = new PhoneBridge(
            host,
            (_, _, _) => Task.FromResult<string?>("ok"),
            (_, _, _) => Task.FromResult(true),
            _ => Task.FromResult<ScreenFramePayload?>(new("dGVzdA==", 1280, 720, "Safari", "WIN-DEV")),
            (touch, _) =>
            {
                receivedTouch = touch;
                return Task.FromResult($"Handled {touch.Action}");
            });
        await bridge.StartAsync();
        using var qr = JsonDocument.Parse(bridge.PairingCode);
        var fields = qr.RootElement;
        var token = fields.GetProperty("token").GetString()!;
        var pin = fields.GetProperty("sha256").GetString();
        var uri = new Uri($"https://{host}:{fields.GetProperty("port").GetInt32()}");

        using var client = new HttpClient(new HttpClientHandler
        {
            UseProxy = false,
            AllowAutoRedirect = false,
            ServerCertificateCustomValidationCallback = (_, cert, _, _) =>
                cert?.GetCertHashString(HashAlgorithmName.SHA256).ToLowerInvariant() == pin
        }) { BaseAddress = uri };

        Assert.Equal(HttpStatusCode.Unauthorized, (await client.PostAsJsonAsync("/v1/screen", new { })).StatusCode);
        Assert.Equal(HttpStatusCode.Unauthorized,
            (await client.PostAsJsonAsync("/v1/touch", new { action = "click", nx = 0.5, ny = 0.5 })).StatusCode);
        Assert.Null(receivedTouch);

        client.DefaultRequestHeaders.Authorization = new("Bearer", token);

        var screenResp = await client.PostAsJsonAsync("/v1/screen", new { });
        Assert.Equal(HttpStatusCode.OK, screenResp.StatusCode);
        var screenJson = await screenResp.Content.ReadFromJsonAsync<JsonElement>();
        Assert.Equal("dGVzdA==", screenJson.GetProperty("imageBase64").GetString());
        Assert.Equal(1280, screenJson.GetProperty("width").GetInt32());
        Assert.Equal(720, screenJson.GetProperty("height").GetInt32());
        Assert.Equal("Safari", screenJson.GetProperty("windowTitle").GetString());
        Assert.Equal("WIN-DEV", screenJson.GetProperty("machineName").GetString());

        foreach (var badTouch in new object[]
        {
            new { action = "drag", nx = 0.5, ny = 0.5 },
            new { action = "click", nx = 1.2, ny = 0.5 },
            new { action = "click", nx = 0.5, ny = -0.1 },
            new { action = "scroll", nx = 0.5, ny = 0.5, deltaY = "fast" }
        })
        {
            Assert.Equal(HttpStatusCode.BadRequest, (await client.PostAsJsonAsync("/v1/touch", badTouch)).StatusCode);
        }

        var touchResp = await client.PostAsJsonAsync("/v1/touch", new { action = "doubleClick", nx = 0.25, ny = 0.75 });
        Assert.Equal(HttpStatusCode.OK, touchResp.StatusCode);
        Assert.Equal("Handled doubleClick", (await touchResp.Content.ReadFromJsonAsync<JsonElement>()).GetProperty("answer").GetString());
        Assert.Equal(new RemoteTouchCommand("doubleClick", 0.25, 0.75, 0), receivedTouch);

        var scrollResp = await client.PostAsJsonAsync("/v1/touch", new { action = "scroll", nx = 0.5, ny = 0.5, deltaY = -5000 });
        Assert.Equal(HttpStatusCode.OK, scrollResp.StatusCode);
        Assert.Equal(new RemoteTouchCommand("scroll", 0.5, 0.5, -1800), receivedTouch);
    }
}
