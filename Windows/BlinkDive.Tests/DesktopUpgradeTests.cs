using System.Windows;
using Xunit;

namespace BlinkDive.Tests;

public sealed class DesktopUpgradeTests
{
    [Fact]
    public void DisplayGeometryIncludesNegativeOriginAndRejectsGap()
    {
        Rect[] displays = [new(0,0,1920,1080),new(-1280,-200,1280,720),new(0,-900,1280,900)];
        Assert.Equal(2, DisplayLayout.Number(new Rect(-1100,-150,600,400), displays));
        Assert.Equal(3, DisplayLayout.Number(new Rect(100,-700,500,500), displays));
        Assert.False(DisplayLayout.Contains(new Point(-500,900), displays));
        Assert.True(DisplayLayout.Contains(new Point(-500,100), displays));
    }

    [Fact]
    public void ExplicitDisplayCommandsDoNotInterpretDictation()
    {
        Assert.Equal(2, DisplayDirective.Parse("switch to second monitor")?.Number);
        Assert.Equal("click Reports", DisplayDirective.Parse("click Reports on display 2")?.Command);
        Assert.Null(DisplayDirective.Parse("type switch to second monitor"));
    }

    [Fact]
    public void SpeechRecoveryOnlyProposesUniqueSafeControl()
    {
        var target = new Target("Project Report", new Rect(10, 10, 80, 30), "Button");
        var duplicate = target with { Box = new Rect(140,10,80,30) };
        Assert.Equal(target, SpeechTargetRecovery.Candidate("Projct Report", [target]));
        Assert.Null(SpeechTargetRecovery.Candidate("Projct Report", [target, duplicate]));
        Assert.Null(SpeechTargetRecovery.Candidate("Project Report", [target]));
        Assert.Null(SpeechTargetRecovery.Candidate("Delet", [new("Delete", new Rect(10,10,80,30),"Button")]));
        Assert.Null(SpeechTargetRecovery.Candidate("Version 12", [new("Version 13", new Rect(10,10,80,30),"Button")]));
    }

    [Fact]
    public void QwenRejectsAbsoluteAndBoundaryCoordinates()
    {
        Assert.True(VisionPlanner.IsQwen3VisionModel("Qwen/Qwen3-VL-8B-Instruct"));
        var action = VisionPlanner.ParseAction("""{"action":"click_point","x":500,"y":250}""", 1600, 1200, strictNormalized:true);
        Assert.Equal(500, action.X);
        Assert.Throws<InvalidOperationException>(() => VisionPlanner.ParseAction("""{"action":"click_point","x":1300,"y":250}""", 1600, 1200, strictNormalized:true));
        Assert.Throws<InvalidOperationException>(() => VisionPlanner.ParseAction("""{"action":"click_point","x":1000,"y":250}""", 1600, 1200, strictNormalized:true));
    }
}
