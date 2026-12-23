using BlinkDive;
using Xunit;

public sealed class LocalChoiceReasonerTests
{
    [Theory]
    [InlineData("Three charges are $17.50, $24.00 and $8.50. Tax and shipping are already included.", "Select the correct total.", "$42.50", "$50.00", "$58.50", 1)]
    [InlineData("Costs are $9.25, $11.75 and $3.00.", "Choose the combined amount.", "$24.00", "$19.00", "$23.00", 0)]
    [InlineData("Amounts are $1,200.50 and $18.25.", "Calculate the sum.", "$1,218.75", "$1,200.50", "$1,219.75", 0)]
    [InlineData("Amounts are $7.00 and $18.00. Shipping is not included.", "Select the total.", "$25.00", "$26.00", "$27.00", -1)]
    [InlineData("Amounts are $7.00 and $18.00.", "Select the average.", "$25.00", "$26.00", "$27.00", -1)]
    public void DecimalSumMustBeUniquelyProven(string ctx,string q,string a,string b,string c,int i)
    {
        var result=LocalChoiceReasoner.Solve(ctx,q,[a,b,c]);
        Assert.Equal(i,result?.Index??-1);
    }
    [Theory]
    [InlineData("The total is $50.00. Policy: amounts below $50 are routine, amounts $50 to $199 require supervisor review, and $200 or more require director review.", "Choose the review level.", "Routine review","Director review","Supervisor review",2)]
    [InlineData("The score is 88. Policy: below 60 means basic, 60 to 89 means intermediate, 90 or more means advanced.", "Select the level.", "Advanced","Intermediate","Basic",1)]
    [InlineData("The score is 90. Policy: below 60 means basic, 60 to 89 means intermediate, 90 or more means advanced.", "Select the level.", "Advanced","Intermediate","Basic",0)]
    [InlineData("The score is 85. Policy: below 90 means basic, 60 to 89 means intermediate, 90 or more means advanced.", "Select the level.", "Advanced","Intermediate","Basic",-1)]
    [InlineData("The total is $199.50. Policy: amounts below $50 are routine, amounts $50 to $199 require supervisor review, and $200 or more require director review.", "Choose the review level.", "Routine review","Director review","Supervisor review",-1)]
    public void IntervalRulesDoNotGuessAtOverlapOrGap(string ctx,string q,string a,string b,string c,int i) =>
        Assert.Equal(i,LocalChoiceReasoner.Solve(ctx,q,[a,b,c])?.Index??-1);
    [Theory]
    [InlineData("The request is needed Thursday morning. Standard delivery arrives Friday afternoon; Express delivery arrives Wednesday; Economy arrives next Monday.", "Pick the appropriate arrival option.", "Standard delivery","Express delivery","Economy delivery",1)]
    [InlineData("Parts are needed Wednesday morning. Premium arrives Tuesday; Ground arrives Thursday; Postal arrives next Monday.", "Choose the delivery option.", "Postal","Ground","Premium",2)]
    [InlineData("Parts are needed Wednesday morning. Premium arrives Tuesday; Ground arrives Monday; Postal arrives next Monday.", "Choose the delivery option.", "Postal","Ground","Premium",-1)]
    [InlineData("Parts are needed Wednesday morning. Premium arrives Wednesday; Ground arrives Thursday; Postal arrives next Monday.", "Choose the delivery option.", "Postal","Ground","Premium",-1)]
    public void DeadlineRequiresExactlyOneCompatibleSchedule(string ctx,string q,string a,string b,string c,int i) =>
        Assert.Equal(i,LocalChoiceReasoner.Solve(ctx,q,[a,b,c])?.Index??-1);


    [Theory]
    [InlineData("There are no missing items and all listed prices match the invoice. Policy: no discrepancies means reconciled; any missing item means incomplete; price mismatch means investigation.", "Incomplete", "Investigation", "Reconciled", 2)]
    [InlineData("One item is missing and all other prices match the invoice. Policy: no discrepancies means reconciled; any missing item means incomplete; price mismatch means investigation.", "Investigation", "Reconciled", "Incomplete", 2)]
    [InlineData("No absent records and all recorded amounts match the ledger. Policy: no issues means approved; any absent record means hold; amount mismatch means inspect.", "Inspect", "Approved", "Hold", 1)]
    [InlineData("One record is absent and all recorded amounts match the ledger. Policy: no issues means approved; any absent record means hold; amount mismatch means inspect.", "Inspect", "Approved", "Hold", 2)]
    [InlineData("One record is absent. Policy: no issues means approved; any absent record means hold; amount mismatch means inspect.", "Inspect", "Approved", "Hold", -1)]
    [InlineData("One record is absent and one amount does not match. Policy: no issues means approved; any absent record means hold; amount mismatch means inspect.", "Inspect", "Approved", "Hold", -1)]
    public void IssuePolicyUsesDisplayedRulesAndAbstainsOnUnknownOrConflictingFacts(string ctx,string a,string b,string c,int idx)=>
        Assert.Equal(idx,LocalChoiceReasoner.Solve(ctx,"Choose the result.",[a,b,c])?.Index??-1);

    [Fact]
    public void PanelUsesCompleteVisibleQuestionAndRealButtons()
    {
        ChoicePanel.Node[] nodes=[
            new(1,"Reload","Button",10,30,50,30,null),
            new(2,"Three charges are $17.50, $24.00 and $8.50. Tax and shipping are already included. Select the correct total.","Text",100,200,800,40,null),
            new(3,"$42.50","Button",100,260,96,48,null),new(4,"$50.00","Button",210,260,96,48,null),new(5,"$58.50","Button",320,260,96,48,null)];
        var panel=ChoicePanel.Identify("Complete the visible review",nodes,90);
        Assert.NotNull(panel);
        Assert.Equal("Select the correct total.",panel!.Question);
        Assert.Contains("Tax and shipping",panel.Context);
        Assert.Equal(4,panel.Options[1].Id);
        Assert.Null(ChoicePanel.Identify("Find the total",nodes,90));
        Assert.Null(ChoicePanel.Identify("Complete the visible review",[new(99,"Delete","Button",500,260,100,48,null),..nodes],90));
    }
}
