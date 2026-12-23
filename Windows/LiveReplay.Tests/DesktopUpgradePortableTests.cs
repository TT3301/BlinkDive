using Xunit;
namespace BlinkDive.Tests;

public sealed class DesktopUpgradePortableTests
{
    [Theory]
    [InlineData("switch to second monitor", 2)]
    [InlineData("focus display 3", 3)]
    [InlineData("切换到第二个屏幕", 2)]
    public void ExplicitScreenRequests(string command, int expected) =>
        Assert.Equal(expected, DisplayDirective.Parse(command)?.Number);

    [Fact] public void DictationIsNotDisplayControl() =>
        Assert.Null(DisplayDirective.Parse("type switch to second monitor"));

    [Fact] public void ClickTargetsAreScoped() =>
        Assert.Equal("click Reports", DisplayDirective.Parse("click Reports on display 2")?.Command);

    [Fact] public void VoiceRecoveryRanksUniqueAndRejectsDangers()
    {
        Assert.Equal(0, VoiceRecoveryRank.Select("Projct Report", ["Project Report"]));
        Assert.Null(VoiceRecoveryRank.Select("Projct Report", ["Project Report","Project Report"]));
        Assert.Null(VoiceRecoveryRank.Select("Project Report", ["Project Report"]));
        Assert.Null(VoiceRecoveryRank.Select("Delet", ["Delete"]));
        Assert.Null(VoiceRecoveryRank.Select("Version 12", ["Version 13"]));
        Assert.Null(VoiceRecoveryRank.Select("Open", ["Close"]));
    }
}
