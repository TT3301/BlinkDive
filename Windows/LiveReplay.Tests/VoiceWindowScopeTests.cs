using BlinkDive;
using Xunit;

public sealed class VoiceWindowScopeTests
{
    [Fact]
    public void DesktopCommandsRequireAnOriginalWindowButConversationAndStopDoNot()
    {
        foreach (var kind in new[] { Operation.Click, Operation.Type, Operation.Scroll,
                                     Operation.Find, Operation.Follow, Operation.Task })
        {
            Assert.False(VoiceWindowScope.Allows(kind, false));
            Assert.True(VoiceWindowScope.Allows(kind, true));
        }
        Assert.True(VoiceWindowScope.Allows(Operation.Ask, false));
        Assert.True(VoiceWindowScope.Allows(Operation.FollowUp, false));
        Assert.True(VoiceWindowScope.Allows(Operation.Stop, false));
    }
}
