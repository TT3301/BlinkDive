using System.Text;
using System.Text.Json.Nodes;
using Xunit;
namespace BlinkDive.Tests;
public sealed class ExperienceArchiveTests : IDisposable
{
    private readonly string dir=Path.Combine(Path.GetTempPath(),"bdive-test-"+Guid.NewGuid());
    private DesktopExperience NewStore()=>new(Path.Combine(dir,Guid.NewGuid()+".json"));
    private static readonly DesktopExperience.Candidate[] Candidates=[new(1,"Blue choice","RadioButton",false),new(2,"Green choice","RadioButton",false)];
    public void Dispose(){if(Directory.Exists(dir))Directory.Delete(dir,true);}
    [Fact] public void RoundTripAndNoRawText()
    {
        var a=NewStore(); var o=a.Observe("Choose blue choice","Synthetic",Candidates);
        a.Record(o,1,DesktopExperience.Outcome.Verified);var archive=a.Export();
        Assert.Equal(1,DesktopExperience.Inspect(archive));
        byte[] payload=Convert.FromBase64String(JsonNode.Parse(archive)!["payload"]!.GetValue<string>());
        Assert.DoesNotContain("blue choice",Encoding.UTF8.GetString(payload),StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("Synthetic",Encoding.UTF8.GetString(payload),StringComparison.OrdinalIgnoreCase);
        var b=NewStore();b.Import(archive);var imported=b.Observe("Choose blue choice","Synthetic",Candidates);
        Assert.Equal(2,b.Priorities(imported)[1]);
    }
    [Theory][InlineData("sha256","bad")][InlineData("platform","macOS")][InlineData("version","unsupported")]
    public void InvalidArchiveDoesNotReplaceExistingState(string field,string value)
    {
        var a=NewStore();var o=a.Observe("Choose blue choice","Synthetic",Candidates);
        a.Record(o,1,DesktopExperience.Outcome.Verified);var before=a.Export();
        var envelope=JsonNode.Parse(before)!.AsObject();envelope[field]=value;
        Assert.ThrowsAny<Exception>(()=>a.Import(Encoding.UTF8.GetBytes(envelope.ToJsonString())));
        Assert.Equal(before,a.Export());
    }
    [Fact] public void ImportInvalidatesOldObservationsAndPreservesExistingFingerprintFormat()
    {
        var a=NewStore();var o=a.Observe("Choose blue choice","Synthetic",Candidates);
        a.Record(o,1,DesktopExperience.Outcome.Verified);a.Import(a.Export());
        Assert.Empty(a.Priorities(o));a.Clear();a.Record(o,1,DesktopExperience.Outcome.Verified);
        Assert.Equal(0,DesktopExperience.Inspect(a.Export()));
    }
    [Fact] public void ArchiveTransfersIndependentLayoutsToFreshProfileAndCounterEvidenceRevokes()
    {
        var trained=NewStore();string goal="Open reports then verify Ready";
        DesktopExperience.Candidate[] Layout(int id,string other)=>[new(id,"Reports","Button",false),new(id+1,other,"Button",false)];
        var a=trained.Observe(goal,"app",Layout(1,"First"));trained.Record(a,1,DesktopExperience.Outcome.Verified);
        var b=trained.Observe(goal,"app",Layout(11,"Second"));trained.Record(b,11,DesktopExperience.Outcome.Verified);
        var fresh=NewStore();var cold=fresh.Observe(goal,"app",Layout(41,"Unseen"));
        Assert.Empty(fresh.Priorities(cold));
        fresh.Import(trained.Export());
        Assert.Empty(fresh.Priorities(cold));
        var unseen=fresh.Observe(goal,"app",Layout(41,"Unseen"));
        Assert.Equal(1,fresh.Priorities(unseen)[41]);
        fresh.Record(unseen,41,DesktopExperience.Outcome.Unchanged);
        fresh.Record(unseen,41,DesktopExperience.Outcome.Unchanged);
        Assert.Empty(fresh.Priorities(fresh.Observe(goal,"app",Layout(51,"Fourth"))));
        fresh.Record(unseen,41,DesktopExperience.Outcome.Verified);
        Assert.Equal(1,fresh.Priorities(fresh.Observe(goal,"app",Layout(51,"Fourth")))[51]);
    }
}
