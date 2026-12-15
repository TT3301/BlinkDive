using System.Net;
using System.Net.Http;
using System.Text.Json;
using Xunit;

namespace BlinkDive.Tests;

public class JevTests
{
    private sealed class Server(string reply) : HttpMessageHandler
    {
        public int Calls { get; private set; }
        public JsonElement Body { get; private set; }
        public string Key { get; } = Guid.NewGuid().ToString();

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            Calls++;
            Assert.Equal(HttpMethod.Post, request.Method);
            Assert.Equal("https://api.typesafe.ai/v1/systemone", request.RequestUri?.AbsoluteUri);
            Assert.Equal("Bearer " + Key, request.Headers.Authorization?.ToString());
            string json = await request.Content!.ReadAsStringAsync(token);
            Assert.DoesNotContain(Key, json);
            Body = JsonSerializer.Deserialize<JsonElement>(json);
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(reply) };
        }
    }

    private const string Reply = """
        {"answers":{"target":{"type":"choice","choice":"c0","confidence":0.9,
         "probabilities":{"c0":0.8,"c1":0.1,"none":0.1}}},"usage":{"input_tokens":357,"output_tokens":38}}
        """;

    [Fact]
    public async Task MapsOpaqueIdsBackToTheOriginalLabelAndTracksUsage()
    {
        var server = new Server(Reply);
        using var client = new HttpClient(server);
        using var model = new JevModel(server.Key, client);
        var requests = new List<TokenUsage?>();
        model.RequestFinished += requests.Add;
        var plan = await model.PlanAsync("Start fresh", ["New Document", "none"], default);
        Assert.Equal("New Document", Assert.Single(plan.Steps!));
        Assert.True(model.SingleButton);
        Assert.Equal(new TokenUsage(357, 38, null), Assert.Single(requests));
        Assert.Equal("jev-1.14.0", server.Body.GetProperty("model").GetString());
        Assert.Equal("Start fresh", server.Body.GetProperty("state").GetString());
        Assert.False(server.Body.TryGetProperty("messages", out _));
        var target = server.Body.GetProperty("questions").GetProperty("target");
        Assert.Equal("choice", target.GetProperty("type").GetString());
        var criteria = target.GetProperty("criteria");
        Assert.Equal("New Document", criteria.GetProperty("c0").GetString());
        Assert.Equal("none", criteria.GetProperty("c1").GetString());
        Assert.True(criteria.TryGetProperty("none", out _));
        Assert.Equal(1, server.Calls);
    }

    [Fact]
    public async Task AControlCalledNoneIsDistinctFromAbstention()
    {
        var server = new Server(Reply);
        using var client = new HttpClient(server);
        using var model = new JevModel(server.Key, client);
        var plan = await model.PlanAsync("Clear the selection", ["NONE", "ALL"], default);
        Assert.Equal("NONE", Assert.Single(plan.Steps!));
    }

    [Theory]
    [InlineData("choice", "score")]
    [InlineData("0.8", "-1")]
    [InlineData("0.8", "0.5")]
    [InlineData("c0", "c3")]
    [InlineData("confidence", "other")]
    [InlineData("target", "unrelated")]
    public async Task RejectsMalformedChoices(string from, string to)
    {
        var server = new Server(Reply.Replace(from, to));
        using var client = new HttpClient(server);
        using var model = new JevModel(server.Key, client);
        await Assert.ThrowsAsync<InvalidOperationException>(() => model.PlanAsync("Start fresh", ["New", "Print"], default));
    }

    [Theory]
    [InlineData("c0", "Send", 0.8, 0.1)]
    [InlineData("none", "Archive", 0.1, 0.8)]
    [InlineData("c0", "Archive", 0.5, 0.4)]
    public async Task RefusalsAndConflictingActionsStillCountAsRequests(string choice, string label, double first, double none)
    {
        var reply = Reply.Replace("\"choice\":\"c0\"", $"\"choice\":\"{choice}\"")
            .Replace("0.8", JsonSerializer.Serialize(first)).Replace("\"none\":0.1", "\"none\":" + JsonSerializer.Serialize(none));
        var server = new Server(reply);
        using var client = new HttpClient(server);
        using var model = new JevModel(server.Key, client);
        var requests = new List<TokenUsage?>();
        model.RequestFinished += requests.Add;
        await Assert.ThrowsAsync<InvalidOperationException>(() => model.PlanAsync("Archive mail", [label, "Print"], default));
        Assert.Equal(new TokenUsage(357, 38, null), Assert.Single(requests));
    }

    [Fact]
    public async Task QuestionsEmptyLabelsAndCancellationStayLocal()
    {
        var server = new Server(Reply);
        using var client = new HttpClient(server);
        using var model = new JevModel(server.Key, client);
        Assert.Throws<InvalidOperationException>(() => new JevModel("a\nb", client));
        await Assert.ThrowsAsync<InvalidOperationException>(() => model.AskAsync("Hello", null, default));
        await Assert.ThrowsAsync<InvalidOperationException>(() => model.PlanAsync("Print", [], default));
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() =>
            model.PlanAsync("Print", ["Print"], new CancellationToken(true)));
        Assert.Equal(0, server.Calls);
    }
}
