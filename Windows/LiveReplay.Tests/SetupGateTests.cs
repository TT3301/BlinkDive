namespace BlinkDive.Tests;
public class SetupGateTests
{
    [Xunit.Theory]
    [Xunit.InlineData(0,1,true,true)]
    [Xunit.InlineData(1,-1,true,true)]
    [Xunit.InlineData(1,4,true,true)]
    [Xunit.InlineData(1,1,false,true)]
    [Xunit.InlineData(1,0,true,false)]
    [Xunit.InlineData(1,3,true,false)]
    public void OnlyCompletedAndConfiguredSetupIsAdmitted(int completed,int language,bool validShortcut,bool expected)
        => Xunit.Assert.Equal(expected, BlinkDive.SetupGate.RequiresGuide(completed,language,validShortcut));
}
