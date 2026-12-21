using System.Windows;
using Xunit;

namespace BlinkDive.Tests;

public class GroundingSkillTests
{
    [Fact]
    public void AntiPromiseDetectsChineseAndEnglishPromises()
    {
        Assert.True(GroundingSkill.IsActionGoal("點擊藍色"));
        Assert.True(GroundingSkill.IsActionGoal("选蓝色"));
        Assert.True(GroundingSkill.IsActionGoal("click blue"));
        Assert.True(GroundingSkill.IsVerbalPromise("好的，选蓝色。我会按你前面说的 iPhone 18 Pro Max、256GB，并加上 AppleCare 来挑选。"));
        Assert.True(GroundingSkill.IsVerbalPromise("Sure, I'll select the blue option for you."));
        Assert.False(GroundingSkill.IsVerbalPromise("你想要哪一種顏色？藍色還是黑色？"));
        Assert.False(GroundingSkill.IsActionGoal("你好"));
    }

    [Fact]
    public void RankCandidatesMatchesBilingualBlueSynonyms()
    {
        var capture = new Rect(0, 0, 1920, 1080);
        var elements = new List<IndexedElement>
        {
            new(1, new Target("Add a trade-in", new Rect(200, 700, 260, 80), "Button")),
            new(2, new Target("Deep Blue", new Rect(1350, 420, 48, 48), "RadioButton", false)),
            new(3, new Target("Silver", new Rect(1410, 420, 48, 48), "RadioButton", true)),
        };

        var cands = GroundingSkill.RankCandidates("點擊藍色", elements, capture);
        Assert.NotEmpty(cands);
        Assert.Equal(2, cands[0].Id);
        Assert.Equal("mid-right", cands[0].Pos);
    }

    [Fact]
    public void ViewportHintRecommendsScrollUpWhenColorHiddenBelowSwatches()
    {
        var capture = new Rect(0, 0, 1920, 1080);
        var elements = new List<IndexedElement>
        {
            new(1, new Target("1TB", new Rect(1300, 260, 220, 80), "RadioButton")),
            new(2, new Target("2TB", new Rect(1300, 360, 220, 80), "RadioButton")),
            new(3, new Target("Add a trade-in", new Rect(300, 820, 300, 80), "Button")),
            new(4, new Target("No trade-in", new Rect(640, 820, 300, 80), "Button")),
        };

        var cands = GroundingSkill.RankCandidates("選藍色", elements, capture);
        string? hint = GroundingSkill.BuildViewportHint("選藍色", elements, cands);
        Assert.NotNull(hint);
        Assert.Contains("up", hint, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void CoordinateConversionRoundTripsWithCroppedCaptureRect()
    {
        // Simulates a maximized Win11 window cropped against VirtualScreen (0,0,1920,1040)
        var captureRect = new Rect(0, 0, 1920, 1040);
        var pt = ScreenVerify.Norm1000ToScreenPoint(captureRect, 500, 250);
        Assert.Equal(960, pt.X);
        Assert.Equal(260, pt.Y);

        var back = ScreenVerify.ScreenPointToNorm1000(captureRect, pt);
        Assert.Equal(500, back.X);
        Assert.Equal(250, back.Y);
    }

    [Fact]
    public void WeakModelJsonAliasesAndThinkBlocksParseCleanly()
    {
        string raw = "<think>user wants to click blue #42</think>\n```json\n{\"action\":\"tap\",\"element_id\":\"42\",\"reason\":\"blue swatch\"}\n```";
        var action = DesktopAgent.ParseAction(raw);
        Assert.Equal("click", action.Action);
        Assert.Equal(42, action.Id);

        string vRaw = "<think>blue circle</think> {\"action\":\"click_xy\",\"x\":\"800\",\"y\":\"450\",\"label\":\"Blue\"}";
        var vAction = VisionPlanner.ParseAction(vRaw, 1600, 900);
        Assert.Equal("click_point", vAction.Action);
        Assert.Equal(800, vAction.X);
        Assert.Equal(450, vAction.Y);

        // Raw pixel coordinates (e.g. 1280x450 on 1600x900 PNG) are rescued into norm1000 automatically
        string pxRaw = "{\"action\":\"click_point\",\"x\":1280,\"y\":450,\"label\":\"Blue\"}";
        var pxAction = VisionPlanner.ParseAction(pxRaw, 1600, 900);
        Assert.Equal(800, pxAction.X);
        Assert.Equal(500, pxAction.Y);
    }

    [Fact]
    public void PromptsAreStrictlyEnglishWithoutCjkLeakage()
    {
        Assert.False(DesktopAgent.ContainsCjk(GroundingSkill.DesktopAgentPrompt));
        Assert.False(DesktopAgent.ContainsCjk(GroundingSkill.VisionAgentPrompt));
        Assert.False(DesktopAgent.ContainsCjk(GroundingSkill.McpGroundingAppendix));
    }

    [Fact]
    public void SingleClickVsMultiStepAndClickBucketsWork()
    {
        Assert.False(GroundingSkill.IsMultiStepGoal("點擊 256GB"));
        Assert.False(GroundingSkill.IsMultiStepGoal("click blue"));
        Assert.True(GroundingSkill.IsMultiStepGoal("點擊256GB然後到結帳頁面看價格"));
        Assert.True(GroundingSkill.IsMultiStepGoal("select blue and go to checkout"));

        Assert.Equal(GroundingSkill.ClickPointBucket(500, 300), GroundingSkill.ClickPointBucket(512, 305));
        Assert.NotEqual(GroundingSkill.ClickPointBucket(500, 300), GroundingSkill.ClickPointBucket(700, 300));
    }
}
