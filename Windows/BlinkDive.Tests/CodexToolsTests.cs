using System.Diagnostics;
using System.Text.Json;
using System.Windows;
using Xunit;

namespace BlinkDive.Tests;

public class CodexToolsTests
{
    [Fact]
    public void TallConfirmationUsesTheOtherSideWhenBothRightCornersCoverTheTarget()
    {
        var area = new Rect(0, 0, 1024, 600);
        var size = new Size(440, 320);
        var target = new Rect(820, 275, 110, 50);
        var position = CodexReview.ConfirmationPosition(area, size, target);
        Assert.Equal(new Point(24, 24), position);
        var narrowGap = new Rect(445, 275, 180, 50);
        Assert.Equal(new Point(0, 0), CodexReview.ConfirmationPosition(area, size, narrowGap));
        Assert.Throws<InvalidOperationException>(() =>
            CodexReview.ConfirmationPosition(area, size, new Rect(380, 275, 260, 50)));
    }

    [Fact]
    public async Task StdioDiscoveryAndRejectedCallsDoNotRequireADesktop()
    {
        var app = typeof(Codex).Assembly.Location;
        var start = new ProcessStartInfo("dotnet")
        {
            UseShellExecute = false,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            ArgumentList = { app, "--mcp" }
        };
        using var server = Process.Start(start)!;
        using var deadline = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        try
        {
            async Task<JsonElement> Request(string line)
            {
                await server.StandardInput.WriteLineAsync(line);
                var response = await server.StandardOutput.ReadLineAsync(deadline.Token);
                return JsonSerializer.Deserialize<JsonElement>(response!);
            }

            var init = await Request("""{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}""");
            Assert.Equal("2025-06-18", init.GetProperty("result").GetProperty("protocolVersion").GetString());
            await server.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","method":"notifications/initialized"}""");
            var list = await Request("""{"jsonrpc":"2.0","id":"list","method":"tools/list"}""");
            Assert.Equal("list", list.GetProperty("id").GetString());
            var tool = Assert.Single(list.GetProperty("result").GetProperty("tools").EnumerateArray());
            Assert.Equal("desktop_action", tool.GetProperty("name").GetString());
            Assert.False(tool.GetProperty("inputSchema").GetProperty("additionalProperties").GetBoolean());
            var catalog = await Request("""{"jsonrpc":"2.0","id":9,"method":"resources/list"}""");
            var resource = Assert.Single(catalog.GetProperty("result").GetProperty("resources").EnumerateArray());
            Assert.Equal("blinkdive://commands", resource.GetProperty("uri").GetString());
            var guide = await Request("""{"jsonrpc":"2.0","id":10,"method":"resources/read","params":{"uri":"blinkdive://commands"}}""");
            Assert.Contains("desktop_action", guide.GetProperty("result").GetProperty("contents")[0].GetProperty("text").GetString());
            var unknown = await Request("""{"jsonrpc":"2.0","id":11,"method":"resources/read","params":{"uri":"blinkdive://screen"}}""");
            Assert.Equal(-32002, unknown.GetProperty("error").GetProperty("code").GetInt32());

            var invalid = await Request("""{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"desktop_action","arguments":{"command":"Click Save","confirm":true}}}""");
            Assert.Equal(-32602, invalid.GetProperty("error").GetProperty("code").GetInt32());
            var ask = await Request("""{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"desktop_action","arguments":{"command":"Ask why?"}}}""");
            Assert.True(ask.GetProperty("result").GetProperty("isError").GetBoolean());
            var malformed = await Request("{");
            Assert.Equal(-32700, malformed.GetProperty("error").GetProperty("code").GetInt32());
            var invalidString = await Request("""{"jsonrpc":"2.0","id":6,"method":"\ud800"}""");
            Assert.Equal(-32600, invalidString.GetProperty("error").GetProperty("code").GetInt32());
            var invalidId = await Request("""{"jsonrpc":"2.0","id":1.5,"method":"ping"}""");
            Assert.Equal(-32600, invalidId.GetProperty("error").GetProperty("code").GetInt32());
            var invalidParams = await Request("""{"jsonrpc":"2.0","id":7,"method":"ping","params":false}""");
            Assert.Equal(-32602, invalidParams.GetProperty("error").GetProperty("code").GetInt32());
            var unsupported = await Request("""{"jsonrpc":"2.0","id":8,"method":"unknown"}""");
            Assert.Equal(-32601, unsupported.GetProperty("error").GetProperty("code").GetInt32());
            var ping = await Request("""{"jsonrpc":"2.0","id":5,"method":"ping"}""");
            Assert.Equal(5, ping.GetProperty("id").GetInt32());
            server.StandardInput.Close();
            await server.WaitForExitAsync(deadline.Token);
            Assert.Equal(0, server.ExitCode);
        }
        finally
        {
            if (!server.HasExited) server.Kill(entireProcessTree: true);
        }
    }
}
