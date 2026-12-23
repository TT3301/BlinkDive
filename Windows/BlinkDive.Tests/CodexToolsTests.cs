using System.Diagnostics;
using System.Text.Json;
using System.Windows;
using Xunit;

namespace BlinkDive.Tests;

public class CodexToolsTests
{
    [Theory]
    [InlineData("BlinkDive", true)]
    [InlineData("20261222-220510-BlinkDive.exe.bak", true)]
    [InlineData("BlinkDive.Tests", true)]
    [InlineData("BlinkDiveNotes", false)]
    public void UpdatedAppCannotTargetItsPreviousHost(string name, bool excluded) =>
        Assert.Equal(excluded, FrontWindow.IsBlinkDiveHost(name));

    [Theory]
    [InlineData("Browser")]
    [InlineData("the web browser")]
    [InlineData("瀏覽器")]
    [InlineData("浏览器")]
    [InlineData("Google Chrome")]
    public void BrowserRequestsReuseTheTargetProcessInsteadOfMatchingPageTitles(string query)
    {
        WindowSummary[] windows = [
            new(1, 10, "notepad", query, Rect.Empty, false, true),
            new(2, 11, "chrome", "Other tab", Rect.Empty, false, false),
            new(3, 11, "chrome", "2048", Rect.Empty, false, false)
        ];
        Assert.Equal(3L, FrontWindow.MatchWindow(windows, query, 3)?.Hwnd);
        Assert.Equal(2L, FrontWindow.MatchWindow(windows, query, 1)?.Hwnd);
        Assert.Null(FrontWindow.MatchWindow(windows[..1], query, 1));
    }

    [Fact]
    public void BrowserFallbackPrefersVisibleWindowsAndRespectsExplicitBrowserNames()
    {
        WindowSummary[] windows = [
            new(1, 10, "chrome", "2048", Rect.Empty, true, false),
            new(2, 11, "msedge", "Chrome help", Rect.Empty, false, true)
        ];
        Assert.Equal(2L, FrontWindow.MatchWindow(windows, "Browser")?.Hwnd);
        Assert.Equal(1L, FrontWindow.MatchWindow(windows, "Chrome", 2)?.Hwnd);
        Assert.Null(FrontWindow.MatchWindow(windows, "Firefox"));
        Assert.Equal(2L, FrontWindow.MatchWindow(windows, "Chrome help")?.Hwnd);
    }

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
                Assert.False(string.IsNullOrEmpty(response), "MCP must reply over stdio even before first-run setup.");
                return JsonSerializer.Deserialize<JsonElement>(response!);
            }

            var init = await Request("""{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}""");
            Assert.Equal("2025-06-18", init.GetProperty("result").GetProperty("protocolVersion").GetString());
            await server.StandardInput.WriteLineAsync("""{"jsonrpc":"2.0","method":"notifications/initialized"}""");
            var list = await Request("""{"jsonrpc":"2.0","id":"list","method":"tools/list"}""");
            Assert.Equal("list", list.GetProperty("id").GetString());
            var tools = list.GetProperty("result").GetProperty("tools").EnumerateArray().ToArray();
            var toolNames = tools.Select(t => t.GetProperty("name").GetString()).ToArray();
            Assert.Contains("session_manage", toolNames);
            Assert.Contains("list_windows", toolNames);
            Assert.Contains("select_window", toolNames);
            Assert.Contains("launch_app", toolNames);
            Assert.Contains("observe_window", toolNames);
            Assert.Contains("desktop_action", toolNames);
            Assert.Contains("action_status", toolNames);
            foreach (var tool in tools)
                Assert.False(tool.GetProperty("inputSchema").GetProperty("additionalProperties").GetBoolean());

            var statusResp = await Request("""{"jsonrpc":"2.0","id":20,"method":"tools/call","params":{"name":"session_manage","arguments":{"action":"status"}}}""");
            Assert.False(statusResp.GetProperty("result").GetProperty("isError").GetBoolean());
            var statusJson = JsonSerializer.Deserialize<JsonElement>(statusResp.GetProperty("result").GetProperty("content")[0].GetProperty("text").GetString()!);
            Assert.False(statusJson.GetProperty("active").GetBoolean());

            var windowsResp = await Request("""{"jsonrpc":"2.0","id":21,"method":"tools/call","params":{"name":"list_windows","arguments":{}}}""");
            Assert.False(windowsResp.GetProperty("result").GetProperty("isError").GetBoolean());
            var windowsJson = JsonSerializer.Deserialize<JsonElement>(windowsResp.GetProperty("result").GetProperty("content")[0].GetProperty("text").GetString()!);
            Assert.All(windowsJson.GetProperty("windows").EnumerateArray(),
                w => Assert.DoesNotContain("BlinkDive", w.GetProperty("process").GetString() ?? "", StringComparison.OrdinalIgnoreCase));
            if (windowsJson.GetProperty("setupRequired").GetBoolean())
            {
                Assert.Empty(windowsJson.GetProperty("windows").EnumerateArray());
                foreach (var call in new[] {
                    """{"jsonrpc":"2.0","id":30,"method":"tools/call","params":{"name":"session_manage","arguments":{"action":"start"}}}""",
                    """{"jsonrpc":"2.0","id":31,"method":"tools/call","params":{"name":"observe_window","arguments":{}}}""",
                    """{"jsonrpc":"2.0","id":32,"method":"tools/call","params":{"name":"desktop_action","arguments":{"command":"Click Save"}}}"""
                })
                {
                    var denied = await Request(call);
                    Assert.True(denied.GetProperty("result").GetProperty("isError").GetBoolean());
                    Assert.Contains("first-run guide", denied.GetProperty("result").GetProperty("content")[0].GetProperty("text").GetString());
                }
            }

            var actionStatusResp = await Request("""{"jsonrpc":"2.0","id":22,"method":"tools/call","params":{"name":"action_status","arguments":{"historyLimit":5}}}""");
            Assert.False(actionStatusResp.GetProperty("result").GetProperty("isError").GetBoolean());

            var endResp = await Request("""{"jsonrpc":"2.0","id":23,"method":"tools/call","params":{"name":"session_manage","arguments":{"action":"end"}}}""");
            Assert.False(endResp.GetProperty("result").GetProperty("isError").GetBoolean());

            var catalog = await Request("""{"jsonrpc":"2.0","id":9,"method":"resources/list"}""");
            var resource = Assert.Single(catalog.GetProperty("result").GetProperty("resources").EnumerateArray());
            Assert.Equal("blinkdive://commands", resource.GetProperty("uri").GetString());
            var guide = await Request("""{"jsonrpc":"2.0","id":10,"method":"resources/read","params":{"uri":"blinkdive://commands"}}""");
            Assert.Contains("desktop_action", guide.GetProperty("result").GetProperty("contents")[0].GetProperty("text").GetString());
            Assert.Contains("session_manage", guide.GetProperty("result").GetProperty("contents")[0].GetProperty("text").GetString());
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

    [Fact]
    public void ParsesAutonomousMcpCommandsAndRejectsUnsafeInputs()
    {
        var press = Command.Parse("Press Ctrl+L");
        Assert.Equal(Operation.Press, press.Kind);
        Assert.NotNull(press.Shortcut);
        Assert.Contains((ushort)0x11, press.Shortcut!.Modifiers);
        Assert.Equal((ushort)'L', press.Shortcut.VirtualKey);

        var enter = Command.Parse("Press Enter");
        Assert.Equal(Operation.Press, enter.Kind);
        Assert.Equal((ushort)0x0D, enter.Shortcut!.VirtualKey);

        var point = Command.Parse("Click point 500 250 for New tab");
        Assert.Equal(Operation.Click, point.Kind);
        Assert.Equal(500, point.PointX);
        Assert.Equal(250, point.PointY);
        Assert.Equal("New tab", point.Text);

        Assert.Throws<InvalidOperationException>(() => Command.Parse("Click point 1500 250"));

        var open = Command.Parse("Open https://example.com");
        Assert.Equal(Operation.Open, open.Kind);
        Assert.Equal("https://example.com/", open.Text);

        var openBare = Command.Parse("Open example.com");
        Assert.Equal(Operation.Open, openBare.Kind);
        Assert.Equal("https://example.com/", openBare.Text);

        Assert.Equal(Operation.Click, Command.Parse("Open Calendar").Kind);
        Assert.Null(Command.NormalizeUrl("javascript:alert(1)"));
        Assert.Null(Command.NormalizeUrl("file:///C:/Windows/System32/cmd.exe"));
    }

    [Fact]
    public void WindowIdentityAndFrameDiffVerificationWork()
    {
        var first = new FrontWindow(1234, 55, new Rect(0, 0, 800, 600));
        var moved = new FrontWindow(1234, 55, new Rect(20, 10, 820, 610));
        var other = new FrontWindow(5678, 55, new Rect(0, 0, 800, 600));
        Assert.True(first.SameWindow(moved));
        Assert.False(first.SameWindow(other));

        var sampleA = new byte[64 * 36 * 3];
        var sampleB = (byte[])sampleA.Clone();
        Assert.Equal(0, ScreenVerify.ComputeDiffPercent(sampleA, sampleB));
        for (int i = 0; i < 300; i++) sampleB[i] = 200;
        Assert.True(ScreenVerify.ComputeDiffPercent(sampleA, sampleB) > 1.0);

        var snapA = new FrameSnapshot(new Rect(0, 0, 800, 600), 800, 600, "New Tab", "aaaa", sampleA, 64, 36);
        var snapSame = new FrameSnapshot(new Rect(0, 0, 800, 600), 800, 600, "New Tab", "aaaa", (byte[])sampleA.Clone(), 64, 36);
        var snapDiff = new FrameSnapshot(new Rect(0, 0, 800, 600), 800, 600, "Example", "bbbb", sampleB, 64, 36);
        Assert.False(ScreenVerify.Compare(snapA, snapSame).ScreenChanged);
        var changed = ScreenVerify.Compare(snapA, snapDiff);
        Assert.True(changed.ScreenChanged);
        Assert.True(changed.TitleChanged);
    }

    [Fact]
    public void SetOfMarkSnapshotAndLaunchCommandsWork()
    {
        var clickIndex = Command.Parse("Click #3");
        Assert.Equal(Operation.Click, clickIndex.Kind);
        Assert.Equal(3, clickIndex.ElementIndex);

        Assert.Equal(new Command(Operation.Launch, "Chrome"), Command.Parse("Open Chrome"));
        Assert.Equal(new Command(Operation.Launch, "Chrome"), Command.Parse("打開 Chrome"));
        Assert.Equal(new Command(Operation.Launch, "Chrome"), Command.Parse("打开 Chrome"));
        Assert.Equal(new Command(Operation.Launch, "記事本"), Command.Parse("啟動 記事本"));
        Assert.Equal(new Command(Operation.Scroll, "down"), Command.Parse("往下滑"));

        var targets = new[]
        {
            new Target("New tab", new Rect(100, 12, 30, 28), "Button"),
            new Target("Address and search bar", new Rect(150, 52, 420, 32), "Edit"),
            new Target("Duplicate OCR", new Rect(102, 14, 28, 26), "OCR"),
        };
        var snapshot = ElementSnapshot.Build(42, "hash1", targets);
        Assert.Equal(2, snapshot.Elements.Count);
        Assert.Equal("New tab", snapshot.Resolve(1, 42)?.Name);
        Assert.Null(snapshot.Resolve(99, 42));
        Assert.Throws<InvalidOperationException>(() => snapshot.Resolve(1, 999));

        using var bitmap = new System.Drawing.Bitmap(640, 360);
        using var graphics = System.Drawing.Graphics.FromImage(bitmap);
        SetOfMark.DrawMarks(graphics, snapshot.Elements, new Rect(0, 0, 640, 360), 1.0, 640, 360);
    }

    [Fact]
    public void VisionPlannerAndRemoteAsrContractsWork()
    {
        var click = VisionPlanner.ParseAction("```json\n{\"action\":\"click_element\",\"id\":4,\"reason\":\"Open new tab\"}\n```");
        var mapped = VisionPlanner.ToCommand(click);
        Assert.Equal(Operation.Click, mapped.Kind);
        Assert.Equal(4, mapped.ElementIndex);

        var launch = VisionPlanner.ParseAction("""{"action":"launch","app":"chrome","reason":"Need browser"}""");
        Assert.Equal(Operation.Launch, VisionPlanner.ToCommand(launch).Kind);

        var point = VisionPlanner.ParseAction("""{"action":"click_point","x":420,"y":120,"label":"Search"}""");
        Assert.Equal(420, VisionPlanner.ToCommand(point).PointX);

        var press = VisionPlanner.ParseAction("""{"action":"press","key":"Ctrl+L"}""");
        Assert.Equal(Operation.Press, VisionPlanner.ToCommand(press).Kind);

        Assert.Throws<InvalidOperationException>(() => VisionPlanner.ParseAction("""{"action":"click_point","x":1200,"y":10}"""));
        Assert.Throws<InvalidOperationException>(() => VisionPlanner.ParseAction("""{"action":"delete_everything"}"""));

        var wav = RemoteAsr.WrapPcm16ToWav(new byte[3200], 16000);
        Assert.Equal(44 + 3200, wav.Length);
        Assert.Equal("RIFF", System.Text.Encoding.ASCII.GetString(wav, 0, 4));
        Assert.Equal("WAVE", System.Text.Encoding.ASCII.GetString(wav, 8, 4));

        Assert.Equal(0, RemoteVoiceRecorder.ComputeRms16(new byte[640]));
        var loud = new byte[640];
        for (int i = 0; i < loud.Length; i += 2)
        {
            short sample = (i % 4 == 0) ? (short)12000 : (short)-12000;
            loud[i] = (byte)(sample & 0xFF);
            loud[i + 1] = (byte)((sample >> 8) & 0xFF);
        }
        Assert.True(RemoteVoiceRecorder.ComputeRms16(loud) > 10000);
    }

    [Fact]
    public void DesktopAnywhereLauncherResolvesSystemSettingsAndMultiStepLaunch()
    {
        Assert.Equal("ms-settings:", AppLauncher.Resolve("Setting")?.ExecutablePath);
        Assert.Equal("ms-settings:", AppLauncher.Resolve("Settings")?.ExecutablePath);
        Assert.Equal("ms-settings:", AppLauncher.Resolve("设置")?.ExecutablePath);
        Assert.Equal("ms-settings:", AppLauncher.Resolve("設定")?.ExecutablePath);
        Assert.Equal("ms-settings:bluetooth", AppLauncher.Resolve("bluetooth")?.ExecutablePath);
        Assert.NotNull(AppLauncher.Resolve("Notepad"));
        Assert.NotNull(AppLauncher.Resolve("Terminal"));
        Assert.NotNull(AppLauncher.Resolve("Task Manager"));
        Assert.Throws<InvalidOperationException>(() => AppLauncher.Resolve("BlinkDive"));

        Assert.True(VoiceWindowScope.Allows(Operation.Launch, sameOriginalWindow: false));
        Assert.True(VoiceWindowScope.Allows(Operation.Open, sameOriginalWindow: false));

        Assert.True(Bar.LooksLikeOpenAppRequest("Open Setting"));
        Assert.True(Bar.LooksLikeOpenAppRequest("打开设置"));
        Assert.True(Bar.TrySplitLeadingLaunch("Open Chrome then open google.com", out string app1, out string rest1));
        Assert.Equal("Chrome", app1);
        Assert.Equal("open google.com", rest1);

        Assert.True(Bar.TrySplitLeadingLaunch("打开设置然后点击深色", out string app2, out string rest2));
        Assert.Equal("设置", app2);
        Assert.Equal("点击深色", rest2);

        // General compositional multi-clause pipeline (zero hardcoded phrases)
        var plan1 = DesktopAgent.TryParseCompositionalPlan("go to edge and open chatgpt.com");
        Assert.NotNull(plan1);
        Assert.Single(plan1!);
        Assert.Equal(LocalStepKind.LaunchApp, plan1[0].Kind);
        Assert.Equal("edge", plan1[0].Value);
        Assert.Equal("https://chatgpt.com/", plan1[0].Url);

        var plan2 = DesktopAgent.TryParseCompositionalPlan("open github.com in edge");
        Assert.NotNull(plan2);
        Assert.Single(plan2!);
        Assert.Equal("https://github.com/", plan2[0].Url);

        var agentAction = DesktopAgent.ParseAction("""{"action":"launch_app","app":"Google Chrome","url":"https://chatgpt.com","reason":"open site"}""");
        Assert.Equal("launch_app", agentAction.Action);
        Assert.Equal("Google Chrome", agentAction.App);
        Assert.Equal("https://chatgpt.com", agentAction.Url);

        // Skydive conversational reply action + plain-text prose fallback
        var replyAction = DesktopAgent.ParseAction("""{"action":"reply","text":"Hi! How can I help you?"}""");
        Assert.Equal("reply", replyAction.Action);
        Assert.Equal("Hi! How can I help you?", replyAction.Text);

        var proseFallback = DesktopAgent.ParseAction("Hello! I can help you control your desktop.");
        Assert.Equal("reply", proseFallback.Action);
        Assert.Contains("Hello", proseFallback.Text);

        var visionReply = VisionPlanner.ParseAction("""{"action":"reply","text":"You have Chrome open."}""");
        Assert.Equal("reply", visionReply.Action);
        Assert.Equal("You have Chrome open.", visionReply.Text);

        // Greeting & conversational detection (never triggers "No app window is open yet")
        Assert.True(DesktopAgent.IsGreetingOrIdentityQuery("hello"));
        Assert.True(DesktopAgent.IsGreetingOrIdentityQuery("你好"));
        Assert.True(DesktopAgent.IsGreetingOrIdentityQuery("what can you do?"));
        Assert.False(DesktopAgent.IsGreetingOrIdentityQuery("Chrome"));
        Assert.True(DesktopAgent.IsNaturalQuestionOrSentence("what is on my screen right now?"));
        Assert.Contains("BlinkDive", DesktopAgent.BuildOfflineAssistantReply("hello"));
        Assert.Contains("BlinkDive", DesktopAgent.BuildOfflineAssistantReply("你好"));

        Assert.True(AppLauncher.GetAvailableAppNames().Length >= 15);
    }

    [Fact]
    public async Task ChatGptStandaloneOAuthAndLocalWhisperAndCodexParserWork()
    {
        // 1. Standalone ChatGPT OAuth authorize URL contains PKCE S256 + public client ID + loopback callback
        string url = ChatGPTAccount.BuildAuthorizeUrl("test-challenge-123", "state-xyz");
        Assert.StartsWith("https://auth.openai.com/oauth/authorize?", url);
        Assert.Contains("client_id=app_EMoamEEZ73f0CkXaXp7hrann", url);
        Assert.Contains("code_challenge_method=S256", url);
        Assert.Contains("localhost%3A1455%2Fauth%2Fcallback", url);

        // 2. ChatGPT SSE Responses parser handles delta + completed + usage cleanly
        string sse = """
            data: {"type":"response.output_text.delta","delta":"{\"action\":\"reply\","}
            data: {"type":"response.output_text.delta","delta":"\"text\":\"Hi there!\"}"}
            data: {"type":"response.completed","response":{"usage":{"input_tokens":42,"output_tokens":12}}}
            data: [DONE]
            """;
        var parsed = await ChatGPTAccount.ParseSseStreamAsync(new System.IO.StringReader(sse), CancellationToken.None);
        Assert.Equal("{\"action\":\"reply\",\"text\":\"Hi there!\"}", parsed.Text);
        Assert.Equal(42, parsed.Usage?.Input);
        Assert.Equal(12, parsed.Usage?.Output);

        // 3. Codex.ParseReply no longer throws "Unexpected Codex tool response." on non-agent_message items
        string codexJsonl = """
            {"type":"item.completed","item":{"type":"reasoning","text":"thinking"}}
            {"type":"item.completed","item":{"type":"plan","text":"step 1"}}
            {"type":"item.completed","item":{"type":"agent_message","text":"{\"action\":\"reply\",\"text\":\"Hello!\"}"}}
            {"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":5}}
            """;
        var codexReply = Codex.ParseReply(codexJsonl);
        Assert.Contains("Hello!", codexReply.Text);

        // 4. Live ChatGPT /codex/models parser filters hidden & preserves priority order
        string modelsJson = """
            {"models":[
              {"slug":"gpt-6.2-sol","visibility":"list","priority":2},
              {"slug":"gpt-6.3-astra","visibility":"list","priority":1},
              {"slug":"internal-old","visibility":"hide","priority":0}
            ]}
            """;
        var liveModels = ChatGPTAccount.ParseAvailableModelsJson(modelsJson);
        Assert.Equal(["gpt-6.3-astra", "gpt-6.2-sol"], liveModels);

        // 5. Local Whisper PCM16 -> float32 + auto-gain + silence padding + dBFS meter
        Assert.Equal(4, LocalWhisperAsr.Models.Length);
        var floats = LocalWhisperAsr.Pcm16ToFloat([0x00, 0x40, 0x00, 0xC0]);
        Assert.Equal(2, floats.Length);
        Assert.InRange(floats[0], 0.49f, 0.51f);
        Assert.InRange(floats[1], -0.51f, -0.49f);
        var prepared = LocalWhisperAsr.PrepareSamplesForWhisper([0x00, 0x08, 0x00, 0xF8]);
        Assert.True(prepared.Length > 10000); // includes 320ms leading + trailing silence
        Assert.InRange(RemoteVoiceRecorder.ComputeMeterLevel(3000), 40, 80);
    }
}
