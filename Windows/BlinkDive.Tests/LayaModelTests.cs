using System.Net;
using System.Net.Http;
using System.Text.Json;
using Xunit;

namespace BlinkDive.Tests;

public class LayaModelTests
{
    [Theory]
    [InlineData("play", 0.95, true)]
    [InlineData("ask", 0.95, false)]
    [InlineData("play", 0.40, false)]
    public async Task ContinuousPlayRequiresAnAffirmativeModelDecision(string choice, double confidence, bool expected)
    {
        var server = new Server(JsonSerializer.Serialize(new { type = "choice", choice, confidence }));
        using var client = new HttpClient(server);
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        Assert.Equal(expected, await model.ChooseContinuousPlayAsync("Play 2048", "chrome", [], default));
        var options = server.Body.GetProperty("questions").GetProperty("next").GetProperty("criteria");
        Assert.Equal(2, options.GetPropertyCount());
        Assert.False(options.TryGetProperty("launch:Browser", out _));
        Assert.DoesNotContain("image", server.Body.ToString());
    }

    [Theory]
    [InlineData("Play 2048 with the arrow keys starting with left.", "left")]
    [InlineData("Play with the arrow keys. Do not start with left.", null)]
    [InlineData("Play with the arrow keys.", null)]
    [InlineData("Play with the arrow keys starting with right.\n[Clarification — Assistant asked: Left? | User answered: Maybe.]", null)]
    public void GameMoveUsesOnlyExplicitDirections(string goal, string? expected)
    {
        Assert.Equal(expected, VisionAgentLoop.RequestedFirstArrow(goal));
    }

    [Theory]
    [InlineData("Go left.", "left")]
    [InlineData("DOWN!", "down")]
    [InlineData("向上", "up")]
    [InlineData("Right arrow", "right")]
    [InlineData("Don't go left", null)]
    [InlineData("Go left and open mail", null)]
    public void GameFollowUpAcceptsOnlyOneExplicitArrow(string speech, string? expected) =>
        Assert.Equal(expected, VisionAgentLoop.SpokenArrow(speech));
    private const string Endpoint = "http://127.0.0.1:8000/v1/systemone";
    private const string Model = "convaiinnovations/laya";
    private const string Selected = """
        {"type":"choice","choice":"c0","probabilities":{"c0":0.9,"c1":0.02,"none":0.08},"route":"auto"}
        """;

    private sealed class Server(string answer) : HttpMessageHandler
    {
        public int Calls { get; private set; }
        public JsonElement Body { get; private set; }

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Calls++;
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Equal(Endpoint, request.RequestUri?.AbsoluteUri);
            Assert.Equal("Bearer test-token", request.Headers.Authorization?.ToString());
            string json = await request.Content!.ReadAsStringAsync(token);
            Assert.DoesNotContain("test-token", json);
            Body = JsonSerializer.Deserialize<JsonElement>(json);
            return new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("{\"answers\":{\"" +
                    Body.GetProperty("questions").EnumerateObject().Single().Name + "\":" + answer + "}}")
            };
        }
    }

    private sealed class Unavailable(bool timeout) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token) =>
            timeout ? throw new TaskCanceledException() :
                Task.FromResult(new HttpResponseMessage(HttpStatusCode.ServiceUnavailable));
    }

    [Fact]
    public async Task LayaDoesNotOfferAlreadyOpenBrowserWhenControlsAreVisible()
    {
        var server = new Server("""{"type":"choice","choice":"click:1","confidence":0.95}""");
        using var client = new HttpClient(server);
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        IndexedElement[] elements = Enumerable.Range(1, 8)
            .Select(i => new IndexedElement(i, new Target($"Video {i}", default, "Hyperlink")))
            .ToArray();
        var action = await model.DecideAsync("打开视频。", "chrome", elements, [], ["Google Chrome", "Browser", "Notepad"], default);
        Assert.Equal("click_element", action.Action);
        var criteria = server.Body.GetProperty("questions").GetProperty("next").GetProperty("criteria");
        Assert.False(criteria.TryGetProperty("launch:Google Chrome", out _));
        Assert.False(criteria.TryGetProperty("launch:Browser", out _));
        Assert.False(criteria.TryGetProperty("launch:Notepad", out _));
    }

    private sealed class FlakyOnceHandler : HttpMessageHandler
    {
        public int Calls { get; private set; }
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Calls++;
            if (Calls == 1) throw new HttpRequestException("transient reset");
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
            {
                Content = new StringContent("""{"answers":{"next":{"type":"choice","choice":"done","confidence":0.95}}}""")
            });
        }
    }

    [Fact]
    public async Task LayaRetriesOnceOnTransientHttpRequestException()
    {
        var handler = new FlakyOnceHandler();
        using var client = new HttpClient(handler);
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        var action = await model.DecideAsync("Done check", "chrome", [], [], [], default);
        Assert.Equal("done", action.Action);
        Assert.Equal(2, handler.Calls);
    }

    [Theory]
    [InlineData(true, "timed out")]
    [InlineData(false, "not loaded")]
    public async Task LayaFailureExplainsRecoveryAndPreservesCancellation(bool timeout, string reason)
    {
        using var client = new HttpClient(new Unavailable(timeout));
        using var model = new LayaModel(Endpoint, Model, null, "Laya", client);
        var error = await Assert.ThrowsAsync<InvalidOperationException>(() => model.PlanAsync("Save", ["Save"], default));
        Assert.Contains(reason, error.Message);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            model.PlanAsync("Save", ["Save"], new CancellationToken(true)));
    }

    [Fact]
    public async Task SystemOneSendsLabelsWithoutScreenshotsAndSelectsOneButton()
    {
        var server = new Server(Selected);
        using var client = new HttpClient(server);
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        string[] labels = ["新增文件", "none"];
        var plan = await model.PlanAsync("新增文件", labels, default);
        Assert.True(model.SingleButton);
        Assert.Equal(Model, model.ModelId);
        Assert.Equal("新增文件", Assert.Single(plan.Steps!));
        Assert.Equal(1, server.Calls);
        var body = server.Body;
        Assert.Equal(Model, body.GetProperty("model").GetString());
        Assert.Equal("zh", body.GetProperty("lang_guess").GetString());
        Assert.False(body.TryGetProperty("image", out _));
        Assert.False(body.TryGetProperty("messages", out _));
        var state = body.GetProperty("state");
        Assert.Equal("新增文件", state.GetProperty("goal").GetString());
        Assert.Equal(labels, state.GetProperty("labels").Deserialize<string[]>());
        var target = body.GetProperty("questions").GetProperty("target");
        Assert.Equal("choice", target.GetProperty("type").GetString());
        var criteria = target.GetProperty("criteria");
        Assert.Equal("新增文件", criteria.GetProperty("c0").GetString());
        Assert.Equal("none", criteria.GetProperty("c1").GetString());
        Assert.True(criteria.TryGetProperty("none", out _));
    }

    [Fact]
    public async Task SupportsConfidenceWithoutProbabilities()
    {
        var server = new Server("""{"type":"choice","choice":"c1","confidence":0.95}""");
        using var client = new HttpClient(server);
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        var plan = await model.PlanAsync("Open", ["New", "Open"], default);
        Assert.Equal("Open", Assert.Single(plan.Steps!));
        Assert.Equal("en", server.Body.GetProperty("lang_guess").GetString());
    }

    [Theory]
    [InlineData("""{"type":"choice","choice":"c0","confidence":0.5}""")]
    [InlineData("""{"type":"choice","choice":"none","confidence":1}""")]
    [InlineData("""{"type":"choice","choice":"c9","confidence":1}""")]
    [InlineData("""{"type":"choice","choice":"c0","confidence":0.98,"probabilities":{"c0":0.4,"c1":0.3,"none":0.3}}""")]
    [InlineData("""{"type":"choice","choice":"c0","route":"review","probabilities":{"c0":0.9,"c1":0.1,"none":0}}""")]
    [InlineData("""{"type":"choice","choice":"c0","abstain":true,"probabilities":{"c0":0.9,"c1":0.1,"none":0}}""")]
    [InlineData("""{"type":"text","choice":"c0","probabilities":{"c0":0.9,"c1":0.1,"none":0}}""")]
    [InlineData("""{"type":"choice","choice":"c0","probabilities":{"c0":1.1,"c1":-0.1,"none":0}}""")]
    [InlineData("""{"type":"choice","choice":"c0","probabilities":{"c0":0.9,"c1":0.7,"none":0}}""")]
    [InlineData("""{"type":"choice","choice":"c0","probabilities":{"c0":0.9,"c9":0.1,"none":0}}""")]
    public async Task RefusesUnsafeOrAmbiguousSelections(string answer)
    {
        using var client = new HttpClient(new Server(answer));
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        await Assert.ThrowsAsync<InvalidOperationException>(() => model.PlanAsync("New", ["New", "Open"], default));
    }

    [Fact]
    public async Task ConfidentChoiceStillPassesThroughLocalActionChecks()
    {
        using var client = new HttpClient(new Server(Selected));
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        await Assert.ThrowsAsync<InvalidOperationException>(() => model.PlanAsync("Archive mail", ["Send", "Archive"], default));
    }

    [Theory]
    [InlineData("click:7", "click_element")]
    [InlineData("scroll:down", "scroll")]
    [InlineData("launch:Notes", "launch")]
    [InlineData("undo", "press")]
    [InlineData("ask", "ask")]
    [InlineData("done", "done")]
    public async Task DesktopChoiceUsesOnlyOfferedActions(string choice, string expected)
    {
        var server = new Server(JsonSerializer.Serialize(new { type = "choice", choice, confidence = 0.95 }));
        using var client = new HttpClient(server);
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        IndexedElement[] elements =
        [
            new(7, new Target("Save", default, "Button")),
            new(9, new Target("Selected", default, "TabItem", true)),
            new(11, new Target("private-value", default, "Edit"))
        ];
        var action = await model.DecideAsync(choice == "launch:Notes" ? "打開 Notes 然後點擊儲存" : "點擊儲存", "Test", elements,
            Enumerable.Range(0, 12).Select(i => $"step {i}").ToArray(), ["Notes"], default);
        Assert.Equal(expected, action.Action);
        if (choice == "click:7") Assert.Equal(7, action.ElementId);
        if (choice == "undo") Assert.Equal("Ctrl+Z", action.Key);
        if (choice == "launch:Notes") Assert.Equal("Notes", action.App);
        Assert.False(model.NeedsImage);
        var criteria = server.Body.GetProperty("questions").GetProperty("next").GetProperty("criteria");
        Assert.False(criteria.TryGetProperty("click:9", out _));
        Assert.DoesNotContain("private-value", server.Body.ToString());
        Assert.DoesNotContain("image", server.Body.ToString());
        Assert.Equal("zh", server.Body.GetProperty("lang_guess").GetString());
        Assert.Equal(8, server.Body.GetProperty("state").GetProperty("history").GetArrayLength());
    }

    [Theory]
    [InlineData("ask", 0.99)]
    [InlineData("press:Left", 0.4)]
    public async Task AmbiguousGameMoveAsksForDirection(string choice, double confidence)
    {
        var server = new Server(JsonSerializer.Serialize(new { type = "choice", choice, confidence }));
        using var client = new HttpClient(server);
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        var action = await model.DecideAsync("Play this game using the arrow keys", "chrome", [], [], [], default);
        Assert.Equal("ask", action.Action);
        Assert.Contains("left, right, up, or down", action.Question);
        Assert.False(LayaModel.IsArrowGame("Display arrow keys", "chrome"));
        Assert.False(LayaModel.IsArrowGame("Play using arrow keys", "notepad"));
    }

    [Fact]
    public async Task ArrowGameOffersNavigationWithoutLaunchingOrClickingBrowserChrome()
    {
        var server = new Server("""{"type":"choice","choice":"press:Left","confidence":0.97}""");
        using var client = new HttpClient(server);
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        var action = await model.DecideAsync("Play the game using arrow keys", "chrome",
            [new(1, new Target("Menu", default, "Button"))], [], ["Browser"], default);
        Assert.Equal("press", action.Action);
        Assert.Equal("Left", action.Key);
        Assert.Equal(Operation.Press, VisionPlanner.ToCommand(action).Kind);
        var options = server.Body.GetProperty("questions").GetProperty("next").GetProperty("criteria");
        Assert.Equal(4, options.EnumerateObject().Count(p => p.Name.StartsWith("press:")));
        Assert.False(options.TryGetProperty("launch:Browser", out _));
        Assert.False(options.TryGetProperty("click:1", out _));
    }

    [Theory]
    [InlineData("press:Left")]
    [InlineData("launch:unlisted")]
    [InlineData("click:77")]
    public async Task DesktopChoiceRejectsInventedActions(string choice)
    {
        using var client = new HttpClient(new Server(JsonSerializer.Serialize(new { type = "choice", choice, confidence = 1 })));
        using var model = new LayaModel(Endpoint, Model, "test-token", "Laya", client);
        await Assert.ThrowsAsync<InvalidOperationException>(() => model.DecideAsync("Save", "App", [], [], [], default));
    }

    [Theory]
    [InlineData("click Save", true)]
    [InlineData("點擊儲存", true)]
    [InlineData("press Enter", true)]
    [InlineData("type Hello", true)]
    [InlineData("帮我打开Chrome浏览器。", true)]
    [InlineData("帮我打开谷歌浏览器。", true)]
    [InlineData("打开一个新的标签页", true)]
    [InlineData("在我現在這個瀏覽器裡面打開新的標籤頁。", true)]
    [InlineData("Chrome", true)]
    [InlineData("YouTube", true)]
    [InlineData("arrange my tabs by topic", false)]
    public void ExplicitVoiceCommandsUseNormalPreview(string speech, bool direct) =>
        Assert.Equal(direct, Bar.IsDirectLayaCommand(speech));

    [Fact]
    public void BasicChineseBrowserAndAppRequestsRouteCleanly()
    {
        Assert.True(Bar.LooksLikeOpenAppRequest("帮我打开Chrome浏览器。"));
        Assert.True(Bar.LooksLikeOpenAppRequest("幫我打開谷歌瀏覽器。"));
        Assert.True(Bar.IsStandaloneInterruptingCommand("帮我打开谷歌浏览器。"));
        Assert.True(Bar.IsStandaloneInterruptingCommand("打开一个新的标签页"));
        Assert.False(Bar.IsStandaloneInterruptingCommand("Product A"));

        Assert.NotNull(AppLauncher.Resolve("Chrome浏览器"));
        Assert.NotNull(AppLauncher.Resolve("谷歌浏览器"));
        Assert.NotNull(AppLauncher.Resolve("Chrome"));
        Assert.True(AppLauncher.TryBrowserRequest("Chrome浏览器", out string? chromeProc));
        Assert.Equal("chrome", chromeProc);
        Assert.True(AppLauncher.TryBrowserRequest("谷歌浏览器", out string? googleChromeProc));
        Assert.Equal("chrome", googleChromeProc);

        Assert.True(EarlyIntent.TryBrowserShortcut("在我現在這個瀏覽器裡面打開新的標籤頁。", out string tabSc, out _));
        Assert.Equal("Press Ctrl+T", tabSc);
    }

    [Theory]
    [InlineData("刪除檔案")]
    [InlineData("发送")]
    [InlineData("支付 $25")]
    [InlineData("Send message")]
    public void SensitiveLabelsRequireReview(string label) => Assert.True(ActionReview.Required(label));

    [Theory]
    [InlineData("Laya", "loaded", true)]
    [InlineData("VLM", "loaded", true)]
    [InlineData("Laya", "configured", false)]
    [InlineData("Cached", "installed", false)]
    [InlineData("ASR", "loaded", false)]
    [InlineData("Install (laya)", "downloading", false)]
    public void OnlyLoadedDecisionAndVisionModelsCanBeSelected(string role, string status, bool usable) =>
        Assert.Equal(usable, new InstaBoxModelRow(Model, role, status).CanUse);
}
