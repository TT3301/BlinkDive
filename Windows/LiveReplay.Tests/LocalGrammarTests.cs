using BlinkDive;
using Xunit;

public sealed class LocalGrammarTests
{
    [Theory]
    [InlineData("Task Click Settings then click Dark then verify Enabled")]
    [InlineData("Local task Click Settings then click Dark then verify Enabled")]
    [InlineData("Please local task: Click Settings then click Dark then verify Enabled")]
    public void DeterministicMultistepKeepsReviewWithoutACloudRoutingRequest(string text)
    {
        var command = Command.Parse(text);
        Assert.Equal(Operation.Click, command.Kind);
        Assert.Equal(new[] { "Settings", "Dark" }, command.Steps);
        Assert.Equal("Enabled", command.Evidence);
        Assert.False(command.CanRunDirectly(false, false));
    }

    [Theory]
    [InlineData("Find Settings then click Delete")]
    [InlineData("Find Settings actually click Delete")]
    [InlineData("Where's Settings I mean click Delete")]
    public void ReadOnlyGuidanceNeverTurnsIntoAClick(string text) =>
        Assert.Equal(Operation.Find, Command.Parse(text).Kind);

    [Theory]
    [InlineData("Task Click Settings then Type Draft")]
    [InlineData("Local task Click Settings then Type Draft")]
    [InlineData("Task Click Settings then")]
    public void InvalidLocalSyntaxNeverFallsThroughToModel(string text) =>
        Assert.Throws<InvalidOperationException>(() => Command.Parse(text));

    [Fact]
    public void ChineseCommandsKeepLatinSpacesAndDoNotTreatPrintAsTyping()
    {
        Assert.Equal(new Command(Operation.Click, "Save As"), Command.Parse("点击 Save As"));
        Assert.Equal(new Command(Operation.Click, "设置"), Command.Parse("请 点击 设置"));
        Assert.Equal(new Command(Operation.Type, "hello world"), Command.Parse("输入 hello world"));
        Assert.Equal(new Command(Operation.Type, "先去然后回来"), Command.Parse("输入 先去然后回来"));
        Assert.Equal(new Command(Operation.Click, "打印"), Command.Parse("打印"));
        Assert.Equal(Operation.Stop, Command.Parse("停止").Kind);
        Assert.Equal(new Command(Operation.Scroll, "down"), Command.Parse("向下滚动"));
        Assert.Equal(new[] { "保存", "打印" }, Command.Parse("点击保存然后点击打印").Steps);
    }
}
