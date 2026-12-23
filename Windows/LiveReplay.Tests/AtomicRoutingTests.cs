using BlinkDive;
using Xunit;

public sealed class AtomicRoutingTests
{
    [Fact]
    public void MultiCorrectionPreservesNearestGuidanceAndQuestions()
    {
        Assert.Equal(new Command(Operation.Find, "Export"),
            Command.Parse("Click Save actually find Print I mean Export"));
        Assert.Equal(new Command(Operation.Ask, "what happens"),
            Command.Parse("Click Save actually ask why I mean what happens"));
        Assert.Equal(new Command(Operation.Find, ""),
            Command.Parse("Find Save actually click Print I mean Export"));
        Assert.Equal(new Command(Operation.Click, "Print"),
            Command.Parse("Click Save actually Print"));
    }

    [Theory]
    [InlineData("输入你好，世界！", "你好，世界！")]
    [InlineData("输入 打开 Chrome，然后打开 example.org", "打开 Chrome，然后打开 example.org")]
    [InlineData("请帮我输入Hello.  ", "Hello.  ")]
    [InlineData("type actually stop, then open chrome.  ", "actually stop, then open chrome.  ")]
    [InlineData("type 你好！", "你好！")]
    [InlineData("輸入完成！", "完成！")]
    public void LiteralTextIsNeverRoutedAsCommands(string raw, string literal)
    {
        Assert.True(Command.RequiresAtomicRouting(raw));
        Assert.Equal(new Command(Operation.Type, literal), Command.Parse(raw));
        Assert.Null(TargetClassifier.TryDecompose(raw, _ => true));
        Assert.Null(new SessionContext().ResolveContextualAction(raw, "chrome", "YouTube", _ => true));
    }

    [Theory]
    [InlineData("Find Aply", "Aply")]
    [InlineData("查找 Apply", "Apply")]
    [InlineData("查找Apply", "Apply")]
    [InlineData("请找到设置", "设置")]
    public void FindStaysLocalAndReadOnly(string raw, string label)
    {
        Assert.True(Command.StartsWithGuidance(raw));
        Assert.Equal(new Command(Operation.Find, label), Command.Parse(raw));
        Assert.Null(TargetClassifier.TryDecompose(raw, _ => true));
        Assert.Null(new SessionContext().ResolveContextualAction(raw, "chrome", "YouTube", _ => true));
    }

    [Theory]
    [InlineData("Open File Explorer, actually stop")]
    [InlineData("Open Chrome, no wait stop")]
    [InlineData("打开 Chrome，不对，停止")]
    [InlineData("Click Apply, actually")]
    [InlineData("Open Chrome then stop")]
    [InlineData("打开 Chrome，然后停止")]
    public void StopCorrectionWinsOverEarlierActions(string raw)
    {
        Assert.True(Command.RequiresAtomicRouting(raw));
        Assert.Equal(Operation.Stop, Command.Parse(raw).Kind);
        Assert.Null(TargetClassifier.TryDecompose(raw, _ => true));
        Assert.Null(new SessionContext().ResolveContextualAction(raw, "chrome", "YouTube", _ => true));
    }

    [Theory]
    [InlineData("Click Apply, no wait click Cancel")]
    [InlineData("点击 Apply，不对，点击 Cancel")]
    public void CorrectionTargetsOnlyReplacement(string raw)
    {
        Assert.Equal(new Command(Operation.Click, "Cancel"), Command.Parse(raw));
        Assert.Null(TargetClassifier.TryDecompose(raw, _ => true));
    }

    [Theory]
    [InlineData("In Notepad, type \"Hello, world!\" then save", "Hello, world!")]
    [InlineData("打开记事本然后输入“你好！”", "你好！")]
    [InlineData("Type the total you calculated", null)]
    [InlineData("Don't type \"a\"", null)]
    [InlineData("Find how to type \"a\"", null)]
    [InlineData("Explain in an example: type \"a\"", null)]
    [InlineData("type \"a\" then enter \"b\"", null)]
    [InlineData("Find a button\n\n[User preferences: type \"unapproved\"]", null)]
    public void OnlyExplicitUserLiteralIsEligible(string raw, string? expected) =>
        Assert.Equal(expected, LayaLiteralAction.Extract(raw));

    [Theory]
    [InlineData("write a new email")]
    [InlineData("enter the building")]
    public void NaturalLanguageDoesNotBecomeLiteralTyping(string raw)
    {
        Assert.NotEqual(Operation.Type, Command.Parse(raw).Kind);
    }

    [Fact]
    public void EvidenceMustBeAnExactVisibleFinalLabel()
    {
        var label = LayaEvidence.Extract("Complete the workflow until Review workflow finished.");
        Assert.Equal("Review workflow finished", label);
        Assert.False(LayaEvidence.Matches(label!, ["Review workflow finished? No"]));
        Assert.True(LayaEvidence.Matches(label!, ["Review workflow finished"]));
        Assert.Null(LayaEvidence.Extract("Complete the workflow"));
    }

    [Theory]
    [InlineData("Press Ctrl+L.", "Ctrl+L")]
    [InlineData("Press Enter!", "Enter")]
    public void ShortcutPunctuationIsSyntaxNotAControl(string raw, string shortcut)
    {
        var cmd = Command.Parse(raw);
        Assert.Equal(Operation.Press, cmd.Kind);
        Assert.Equal(shortcut, cmd.Shortcut!.Label);
    }
}
