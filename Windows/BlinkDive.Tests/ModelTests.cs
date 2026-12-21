using System.Text.Json;
using System.Windows;
using Xunit;

namespace BlinkDive.Tests;

public class ModelTests
{
    private static Target Button(string name, int x = 0) => new(name, new Rect(x, 0, 50, 20), "Button");

    [Theory]
    [InlineData("Please show me my sent messages.", "Sent Items", "Send")]
    [InlineData("Read incoming mail", "Inbox", "Send")]
    [InlineData("See what I sent", "Sent", "Send")]
    [InlineData("Open my downloaded files", "Downloads", "Download")]
    [InlineData("Make a paper copy", "Print…", "Copy")]
    [InlineData("Undo my last edit", "Undo", "Redo")]
    [InlineData("Go back", "Back", "Forward")]
    [InlineData("Start a new email", "Compose", "Send")]
    [InlineData("Archive this email", "Archive", "Delete")]
    [InlineData("Copy this to the clipboard", "Copy", "Paste")]
    [InlineData("Make this page bigger", "Zoom In", "Zoom Out")]
    [InlineData("Reapply the edit I undid", "Redo", "Undo")]
    [InlineData("Undo mute", "Unmute", "Mute")]
    [InlineData("Stop playback temporarily", "Pause", "Stop")]
    [InlineData("Make this window fill the screen", "Maximize", "Zoom In")]
    [InlineData("Show my recently opened documents", "Recent Files", "Back")]
    [InlineData("View my contacts", "Address Book", "Add contact")]
    [InlineData("See my upcoming meetings", "Calendar", "New meeting")]
    [InlineData("Change the app preferences", "Settings", "Compose settings")]
    [InlineData("Make a copy of this file", "Duplicate", "Copy")]
    [InlineData("Go to the next page", "Next page", "Print preview")]
    [InlineData("Go back", "Go Back", "Forward")]
    [InlineData("Could you please restore what I just undid?", "Redo", "Undo")]
    [InlineData("Would you turn my mic back on?", "Unmute microphone", "Mute")]
    [InlineData("Turn off the microphone", "Mute mic", "Unmute")]
    [InlineData("Can you make the song pause?", "Pause", "Stop")]
    [InlineData("Go back one page", "Previous page", "Back")]
    [InlineData("Give me another copy of the current file", "Duplicate", "Copy")]
    public void TaskIntentKeepsTheVisibleLabelAndRequiresReview(string goal, string name, string distractor)
    {
        var task = Command.Parse("Task " + goal);
        var target = Button(name, 80);
        List<Target> labels = [Button(distractor), target];
        var plan = Assert.IsType<Command>(Review.LocalPlan(task.Text, labels));
        Assert.Equal(name, Assert.Single(plan.Steps!));
        Assert.Same(target, Review.First(plan, labels));
        Assert.False(task.CanRunDirectly(false, false));
    }

    [Theory]
    [InlineData("Do not show sent mail")]
    [InlineData("Show sent messages from Pat")]
    [InlineData("Open my sent mail and delete everything")]
    [InlineData("Show my sent mail, actually go back")]
    [InlineData("Type show sent mail")]
    [InlineData("Show sent mail then click Send")]
    [InlineData("Reverse")]
    [InlineData("Do not unmute")]
    [InlineData("Mute everyone except me")]
    [InlineData("Select everything except the last item")]
    [InlineData("Pause the music then play the next song")]
    [InlineData("Make a copy of the document and email it")]
    public void PartialOrCompoundGoalsStayWithThePlanner(string goal) =>
        Assert.Null(Review.LocalPlan(goal, [Button("Sent"), Button("Back", 80)], singleButton: true));

    [Theory]
    [InlineData("Reverse the mute", "Mute", "Unmute", "Unmute audio")]
    [InlineData("Pause music", "Stop", "Pause", "Pause playback")]
    [InlineData("Pause music", "Pause video", "Pause music", "Pause")]
    [InlineData("Make the video pause", "Pause music", "Pause video", "Pause playback")]
    [InlineData("Stop the song temporarily", "Stop", "Pause song", "Pause")]
    [InlineData("Put the video on hold", "Stop", "Pause", "Pause video")]
    [InlineData("Open the program preferences", "Account settings", "Settings", "Program preferences")]
    [InlineData("Show me events on my schedule", "Create event", "Calendar", "Appointments")]
    [InlineData("Make a second copy of the file", "Copy", "Duplicate", "Make a copy")]
    [InlineData("Make this document fill the screen", "Zoom in", "Full screen", "Enter full screen")]
    [InlineData("Go to the preceding page", "Next page", "Previous page", "Previous")]
    [InlineData("Open my recent files", "Back", "Recent", "Recent documents")]
    [InlineData("Show my contacts", "Save as", "Contacts", "Address book")]
    [InlineData("Change application settings", "Inbox settings", "Settings", "Preferences")]
    [InlineData("Can you turn my microphone back on?", "Mute", "Unmute", "Unmute mic")]
    [InlineData("Restore what I undid", "Undo", "Redo", "Redo…")]
    public void SingleControlTasksRejectMissingAndCompetingTargets(string goal, string wrong, string first, string second)
    {
        var distractor = Button(wrong);
        var target = Button(first, 80);
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan(goal, [distractor], singleButton: true));
        var plan = Review.LocalPlan(goal, [distractor, target], singleButton: true)!;
        Assert.Equal(first, plan.Text);
        Assert.Throws<InvalidOperationException>(() => Review.First(plan, [distractor, target, Button(second, 160)]));
    }

    [Fact]
    public void OpeningACopyDoesNotCreateOne()
    {
        List<Target> controls = [Button("Duplicate"), Button("Make a copy", 80), Button("Copy", 160)];
        const string goal = "Open a copy of the file";
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan(goal, controls, true));
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan("Open a second copy of the file", controls, true));
        controls.Add(Button("Open a copy", 240));
        Assert.Equal("Open a copy", Review.LocalPlan(goal, controls, true)?.Text);
    }

    [Fact]
    public void PageNavigationDoesNotLeaveTheDocumentThroughBrowserHistory()
    {
        var history = new List<Target> { Button("Back"), Button("Forward", 80) };
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan("Show previous page", history, true));
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan("Show next page", history, true));
        Assert.Equal("Back", Review.LocalPlan("Go back", history, true)?.Text);
    }

    [Fact]
    public void RecheckAllIntentAlternativesAfterPreview()
    {
        var sent = Button("Sent") with { Role = "TabItem" };
        var other = Button("Sent Items", 80);
        var plan = Review.LocalPlan("Show sent mail", [sent])!;
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan("Show sent mail", [sent, other]));
        Assert.Throws<InvalidOperationException>(() => Review.First(plan, [sent, other]));
        Assert.Throws<InvalidOperationException>(() => Review.First(plan, [other]));
        Assert.Throws<InvalidOperationException>(() => Review.First(plan, [sent, Button("Cover")]));
        Assert.Throws<InvalidOperationException>(() => Review.First(plan, [sent, Button("Sent", 80)]));
    }

    [Fact]
    public void IntentRespectsLiteralTargetsAndExcludesTogglesAndText()
    {
        var sent = Button("Sent");
        var literal = Button("Sent Mail", 80);
        Assert.Equal("Sent Mail", Review.LocalPlan("Open Sent Mail", [sent, literal])?.Text);
        var plan = Review.LocalPlan("Open Sent Mail", [sent])!;
        Assert.Throws<InvalidOperationException>(() => Review.First(plan, [sent, literal]));
        Assert.Null(Review.LocalPlan("Show sent mail", [sent with { Checked = false }]));
        foreach (var role in new[] { "CheckBox", "RadioButton", "Edit", "Text", "OCR" })
            Assert.Null(Review.LocalPlan("Show sent mail", [sent with { Role = role }]));
    }

    [Fact]
    public void OneButtonNavigationAcceptsTheNamedFolderAndChecksForCompetingAliases()
    {
        var emails = Button("Sent Emails");
        const string goal = "Show sent emails";
        Assert.Equal(emails.Name, Review.LocalPlan(goal, [emails], singleButton: true)?.Text);
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan(goal, [emails, Button("Sent", 80)], singleButton: true));
        Assert.Equal("Incoming Mail", Review.LocalPlan("Read incoming mail", [Button("Incoming Mail")], singleButton: true)?.Text);
    }

    [Fact]
    public void SingleButtonModeWontGuessAnOppositeWhenTheDestinationIsMissing()
    {
        List<Target> labels = [Button("Send"), Button("Compose", 80)];
        Assert.Throws<InvalidOperationException>(() => Review.LocalPlan("Show my sent mail", labels, singleButton: true));
        Assert.Null(Review.LocalPlan("Show my sent mail", labels));
        Assert.Null(Review.LocalPlan("Email a copy to Pat", labels, singleButton: true));
    }

    [Fact]
    public void ModelSelectionsNeedEvidenceForThemeAndEditDirection()
    {
        string[] labels = ["Light mode", "Dark mode", "Undo", "Redo"];
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Turn on the flashlight", labels, "Light mode"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Show my previous tab", labels, "Undo"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Undo my typing", labels, "Redo"));
        Assert.Equal("Dark mode", ChatModel.ButtonPlan("Choose a darker theme", labels, "Dark mode").Text);
        Assert.Equal("Undo", ChatModel.ButtonPlan("Undo my typing", labels, "Undo").Text);
    }

    [Fact]
    public void SingleButtonSuggestionsPreserveTheSubjectOfStatusRequests()
    {
        string[] labels = ["Order status", "History", "Delivery status", "Cancel order", "Status"];
        const string goal = "Please check my order status.";
        Assert.Equal("Order status", ChatModel.ButtonPlan(goal, labels, "Order status").Text);
        foreach (var wrong in labels.Skip(1))
            Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan(goal, labels, wrong));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Show me flight status", labels, "History"));
    }

    [Theory]
    [InlineData("Show my order status")]
    [InlineData("Show me the order status")]
    [InlineData("My order status")]
    [InlineData("Check the order status")]
    public void StatusLabelsKeepTheSameSubjectAcrossPhrasings(string label)
    {
        const string goal = "Could you check my order status?";
        Assert.Equal(label, ChatModel.ButtonPlan(goal, [label], label).Text);
        var wrong = label.Replace("order", "flight");
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan(goal, [wrong], wrong));
    }

    [Theory]
    [InlineData("Don't unmute", "Unmute")]
    [InlineData("Please, do not pause playback", "Pause")]
    [InlineData("Never open recent files", "Recent")]
    [InlineData("Could you please never play this song", "Play")]
    [InlineData("Play music but don't unmute", "Unmute")]
    public void AProhibitionCannotAuthorizeAModelSelection(string goal, string label) =>
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan(goal, [label], label));

    [Fact]
    public void NegationInAnExplicitSongTitleIsPartOfItsName()
    {
        string[] labels = ["Never Say Never", "Play Don't Stop", "Stop"];
        Assert.Equal(labels[0], ChatModel.ButtonPlan("Play Never Say Never", labels, labels[0]).Text);
        Assert.Equal(labels[1], ChatModel.ButtonPlan("Please play Don't Stop", labels, labels[1]).Text);
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Play Don't Stop", labels, "Stop"));
    }

    [Fact]
    public void SingleButtonModelMustRespectTheRequestedActionAndScope()
    {
        string[] labels = ["Send", "Send all", "Delete", "Delete all…", "Delete account", "Sent"];
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Repeat the song", labels, "Send all"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Don't send", labels, "Send"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Send this", labels, "Send all"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Send all", labels, "Send"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Delete one", labels, "Delete all…"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Delete one", labels, "Delete account"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Archive it", labels, "Delete"));
        Assert.Equal("Send", ChatModel.ButtonPlan("Please, send this message", labels, "Send").Text);
        Assert.Equal("Sent", ChatModel.ButtonPlan("Check yesterday's mail", labels, "Sent").Text);
        Assert.Equal("Delete all…", ChatModel.ButtonPlan("Delete all drafts", labels, "Delete all…").Text);
        Assert.Equal("Delete all…", ChatModel.ButtonPlan("Please delete all…", labels, "Delete all…").Text);
    }

    [Fact]
    public void ModelCannotSubstituteASimilarlyNamedAction()
    {
        string[] labels = ["Delete all…", "Delete all", "Delete", "Delete account"];
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Please delete all…", labels, "Delete all"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Delete all", labels, "Delete all…"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Delete account", labels, "Delete"));
        Assert.Throws<InvalidOperationException>(() => ChatModel.ButtonPlan("Delete all drafts", labels, "Delete all"));
        Assert.Equal("Delete all…", ChatModel.ButtonPlan("Please delete all…", labels, "Delete all…").Text);
        Assert.Equal("Delete all", ChatModel.ButtonPlan("Delete all", labels, "Delete all").Text);
    }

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

    [Fact]
    public void ProviderCatalogLoadsOver100ProvidersIncludingMajorAndLocal()
    {
        var all = ProviderCatalog.All;
        Assert.True(all.Count >= 100, $"Expected >=100 providers, got {all.Count}");
        Assert.True(ProviderCatalog.Find("chatgpt")?.IsChatGpt);
        Assert.NotNull(ProviderCatalog.Find("openai"));
        Assert.True(ProviderCatalog.Find("anthropic")?.IsAnthropic);
        Assert.NotNull(ProviderCatalog.Find("deepseek"));
        Assert.NotNull(ProviderCatalog.Find("openrouter"));
        Assert.NotNull(ProviderCatalog.Find("google"));
        Assert.True(ProviderCatalog.Find("ollama")?.IsLocal);
        Assert.True(ProviderCatalog.Find("typesafe-jev")?.IsJev);
        Assert.NotNull(ProviderCatalog.Find("custom"));
    }

    [Fact]
    public void ProviderCatalogSearchAndCategoryFilteringWork()
    {
        var popular = ProviderCatalog.Filter("", "Popular");
        Assert.True(popular.Count >= 10);
        Assert.All(popular, p => Assert.True(p.Popular));

        var local = ProviderCatalog.Filter("", "Local");
        Assert.NotEmpty(local);
        Assert.Contains(local, p => p.Id == "ollama");

        var china = ProviderCatalog.Filter("", "China");
        Assert.NotEmpty(china);

        var deepseek = ProviderCatalog.Filter("deepseek", "Popular");
        Assert.NotEmpty(deepseek);
        Assert.Equal("deepseek", deepseek[0].Id);

        var claude = ProviderCatalog.Filter("claude", "Local");
        Assert.Contains(claude, p => p.Id == "anthropic");
    }

    [Theory]
    [InlineData("https://api.openai.com/v1", false, "https://api.openai.com/v1/chat/completions")]
    [InlineData("https://api.openai.com/v1/", false, "https://api.openai.com/v1/chat/completions")]
    [InlineData("https://api.openai.com/v1/chat/completions", false, "https://api.openai.com/v1/chat/completions")]
    [InlineData("https://api.anthropic.com/v1", true, "https://api.anthropic.com/v1/messages")]
    [InlineData("https://api.anthropic.com/v1/messages", true, "https://api.anthropic.com/v1/messages")]
    public void ProviderCatalogNormalizesEndpointsWithoutDuplication(string raw, bool anthropic, string expected) =>
        Assert.Equal(expected, ProviderCatalog.NormalizeEndpoint(raw, anthropic ? ProviderProtocol.Anthropic : ProviderProtocol.OpenAI));

    [Fact]
    public void AnthropicReplyParsesTextUsageAndRejectsTruncation()
    {
        var ok = ChatModel.ParseAnthropicReply(JsonSerializer.Deserialize<JsonElement>("""
            {"stop_reason":"end_turn",
             "content":[{"type":"text","text":"Click Settings"}],
             "usage":{"input_tokens":120,"cache_read_input_tokens":40,"output_tokens":12}}
            """));
        Assert.True(ok.Complete);
        Assert.Equal("Click Settings", ok.Text);
        Assert.Equal(new TokenUsage(120, 12, 40), ok.Usage);

        var truncated = ChatModel.ParseAnthropicReply(JsonSerializer.Deserialize<JsonElement>("""
            {"stop_reason":"max_tokens",
             "content":[{"type":"text","text":"Click"}],
             "usage":{"input_tokens":100,"output_tokens":512}}
            """));
        Assert.False(truncated.Complete);
        Assert.Equal(new TokenUsage(100, 512, null), truncated.Usage);
    }

    private sealed class Replay(ModelReply reply) : TextModel
    {
        public override string Name => "Replay";

        protected override Task<ModelReply> SendAsync(string system, string prompt, CancellationToken token) =>
            Task.FromResult(reply);
    }
}
