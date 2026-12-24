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

    [Xunit.Fact]
    public void AllNonModelRequirementsAreMandatory()
    {
        for (int i = 0; i < 16; i++)
        {
            bool a = (i & 1) != 0, b = (i & 2) != 0, c = (i & 4) != 0, d = (i & 8) != 0;
            for (int m = 0; m < 4; m++)
            {
                bool verified = (m & 1) != 0, skipped = (m & 2) != 0;
                Xunit.Assert.Equal(i == 15 && (m == 1 || m == 2), BlinkDive.SetupGate.CanFinish(a,b,c,d,verified,skipped));
            }
        }
    }
}
