using System.Text.Json;
using System.Windows;
using Xunit;

namespace BlinkDive.Tests;

public class ModelTests
{
    [Fact]
    public void OnlyExactUnambiguousActionsCanSkipPlanning()
    {
        var button = new Target("Settings", new Rect(0, 0, 50, 20), "Button");
        Assert.Equal("Settings", Review.LocalPlan("Open settings", [button])?.Text);
        Assert.Null(Review.LocalPlan("Open Settings", [button with { Role = "Edit" }]));
        Assert.Null(Review.LocalPlan("Click Set", [button]));
        Assert.Null(Review.LocalPlan("Click Settings then enable dark mode", [button]));
        Assert.Null(Review.LocalPlan("Click Settings then click Print", [button]));
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan("Click Settings", [button, button]));
    }

    [Fact]
    public void ButtonPhrasesNeedOneLiteralStepAndRespectLiteralLabels()
    {
        var button = new Target("Settings", new Rect(0, 0, 50, 20), "Button");
        var link = new Target("Settings", new Rect(80, 0, 50, 20), "Hyperlink");
        const string goal = "Click the Settings button";
        Assert.Equal("Settings", Review.LocalPlan(goal, [button])?.Text);
        Assert.Equal("Settings", Review.LocalPlan("Open Settings button", [button])?.Text);
        Assert.Equal("Settings", Review.LocalPlan(goal + ".", [button])?.Text);
        var focus = button with { Name = "Focus Mode" };
        Assert.Equal("Focus Mode", Review.LocalPlan("Click Focus Mode button", [focus])?.Text);
        Assert.Null(Review.LocalPlan("Click Focus Mode button", [button with { Name = "Mode" }]));
        var article = button with { Name = "The Settings", Box = link.Box };
        Assert.Equal(article.Name, Review.LocalPlan(goal, [article])?.Text);
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan(goal, [button, article]));
        Assert.Null(Review.LocalPlan(goal, [link]));
        Assert.Null(Review.LocalPlan("Click Set button", [button]));
        Assert.Null(Review.LocalPlan("Click the Settings button then click Dark", [button]));
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan(goal, [button, link]));
        var literal = link with { Name = "The Settings button" };
        Assert.Equal(literal.Name, Review.LocalPlan(goal, [button, literal])?.Text);
    }

    [Fact]
    public void UsageCountsCachedTokensWithinTheInput()
    {
        var codex = Codex.ParseReply("""
            {"type":"item.completed","item":{"type":"agent_message","text":"OK"}}
            {"type":"turn.completed","usage":{"input_tokens":150,"cached_input_tokens":80,"output_tokens":4}}
            """);
        var chat = ChatModel.ParseReply(JsonSerializer.Deserialize<JsonElement>("""
            {"choices":[{"finish_reason":"stop","message":{"content":"OK"}}],
             "usage":{"prompt_tokens":150,"prompt_tokens_details":{"cached_tokens":80},"completion_tokens":4}}
            """));
        Assert.Equal(new ModelReply("OK", new TokenUsage(150, 4, 80)), codex);
        Assert.Equal(codex, chat);
        Assert.Null(TokenUsage.Read(JsonSerializer.Deserialize<JsonElement>("""{"usage":null}""")));
    }

    [Fact]
    public async Task TruncatedAnswersAreRejectedAndStillCounted()
    {
        var reply = ChatModel.ParseReply(JsonSerializer.Deserialize<JsonElement>("""
            {"choices":[{"finish_reason":"length","message":{"content":"Print"}}],
             "usage":{"prompt_tokens":80,"completion_tokens":256}}
            """));
        using var model = new Replay(reply);
        TokenUsage? observed = null;
        model.RequestFinished += usage => observed = usage;
        await Assert.ThrowsAsync<InvalidOperationException>(() => model.AskAsync("Test", null, default));
        Assert.Equal(new TokenUsage(80, 256, null), observed);
    }

    [Theory]
    [InlineData("http://example.com/chat")]
    [InlineData("https://example.com/chat?query=1")]
    [InlineData("https://example.com/chat#fragment")]
    public void RejectsUnsupportedEndpoints(string url) =>
        Assert.Throws<InvalidOperationException>(() => new ChatModel(url, "test", true));

    private sealed class Replay(ModelReply reply) : ModelClient
    {
        public override string Name => "Replay";

        protected override Task<ModelReply> SendAsync(string system, string prompt, CancellationToken token) =>
            Task.FromResult(reply);
    }
}
