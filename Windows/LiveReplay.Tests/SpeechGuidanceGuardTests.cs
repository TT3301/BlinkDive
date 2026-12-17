using BlinkDive;
using Xunit;

public sealed class SpeechGuidanceGuardTests
{
    [Fact]
    public void LastRecognitionCannotPromoteExplicitFindToAction()
    {
        var guard = new SpeechGuidanceGuard();
        Command? Hear(string text) => guard.Accept(text, Command.Parse(text));
        Assert.Equal(Operation.Find, Hear("Find Settings")?.Kind);
        Assert.Null(Hear("Click Settings"));
        Assert.Null(Hear("Type something"));
        Assert.Null(Hear("Find Settings actually click Dark"));
        Assert.Null(Hear("where's"));
        Assert.Equal("Dark", Hear("Find Settings actually find Dark")?.Text);
        Assert.Equal(Operation.Stop, Hear("Stop")?.Kind);
    }

    [Fact]
    public void NewUtteranceStillAcceptsAnExplicitClick()
    {
        var guard = new SpeechGuidanceGuard();
        Assert.Equal(Operation.Click, guard.Accept("Click Settings", Command.Parse("Click Settings"))?.Kind);
    }
}
