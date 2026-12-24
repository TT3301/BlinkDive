using Xunit;
namespace BlinkDive;
public sealed class DesktopExecutionGuardTests
{
    [Theory]
    [InlineData("Scroll down slowly.", "down")]
    [InlineData("Slowly scroll up", "up")]
    [InlineData("scroll slowly down", "down")]
    [InlineData("缓慢向下滚动", "down")]
    [InlineData("向上慢慢滚动", "up")]
    public void RecognizesWholeSlowRequest(string text, string direction)
    {
        var cmd=Command.Parse(text);
        Assert.Equal(Operation.Scroll,cmd.Kind);
        Assert.Equal(direction,cmd.Text);
        Assert.True(cmd.SlowScroll);
    }

    [Fact] public void NormalScrollRemainsLocal() => Assert.False(Command.Parse("Scroll down.").SlowScroll);

    [Theory]
    [InlineData(360,false,true)]
    [InlineData(600,true,true)]
    [InlineData(1800,false,false)]
    [InlineData(int.MinValue,true,true)]
    public void ScrollIsBounded(int amount,bool up,bool paced)
    {
        var p=DesktopExecutionGuard.WheelPulses(amount,up,paced);
        Assert.All(p,v=>Assert.Equal(up,v>0));
        Assert.InRange(p.Length,1,8);
        if(paced) Assert.All(p,v=>Assert.Equal(120,Math.Abs(v)));
        else Assert.Single(p);
    }

    [Theory]
    [InlineData("A","AB","B",true)]
    [InlineData("A old Z","A new Z","new",true)]
    [InlineData("old","new","new",true)]
    [InlineData("old","old","old",false)]
    [InlineData("A","BB","B",false)]
    [InlineData("A","ABAB","B",false)]
    [InlineData(null,"new","new",false)]
    public void RequiresSingleObservedTextMutation(string? before,string? after,string typed,bool expected) =>
        Assert.Equal(expected,DesktopExecutionGuard.VerifiedTextInsertion(before,after,typed));

    [Theory]
    [InlineData("Click Save",true)]
    [InlineData("Set the title to Alpha",true)]
    [InlineData("Show me where Save is",false)]
    [InlineData("What happens if I click Save?",false)]
    [InlineData("Find Dark",false)]
    [InlineData("不要点击保存",false)]
    public void DoesNotConfuseGuidanceWithExecution(string goal,bool expected) =>
        Assert.Equal(expected,DesktopExecutionGuard.ExplicitExecution(goal));
}
