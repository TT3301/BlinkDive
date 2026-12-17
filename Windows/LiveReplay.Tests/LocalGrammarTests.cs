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
}
