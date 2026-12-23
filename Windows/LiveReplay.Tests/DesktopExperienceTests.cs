using Xunit;
namespace BlinkDive;
public class DesktopExperienceTests
{
    private static DesktopExperience.Candidate C(int id, string text, string role = "Button", bool? selected = null) => new(id,text,role,selected);
    private static string NewPath() => Path.Combine(Path.GetTempPath(),"bd-learning-"+Guid.NewGuid(),"memory.json");
    [Fact] public void LearnsVerifiedRouteAcrossSessionsAndRemapsCurrentIds()
    {
        var path = NewPath();
        try
        {
            var store = new DesktopExperience(path);
            var first = store.Observe("Open report then verify Ready","app", [C(1,"Reports"),C(2,"Other")]);
            Assert.Null(store.Hint(first));
            store.Record(first,1,DesktopExperience.Outcome.Verified);
            var reopened = new DesktopExperience(path);
            var fresh = reopened.Observe("open report then verify ready!","app",[C(42,"Other"),C(17,"Reports")]);
            Assert.Contains("#17 was part of a previously verified task",reopened.Hint(fresh));
            Assert.Null(reopened.Hint(reopened.Observe("Open report then verify Ready","different",[C(17,"Reports"),C(42,"Other")])));
            Assert.Null(reopened.Hint(reopened.Observe("Open report then verify Ready","app",[C(17,"Reports"),C(42,"New")])));
            Assert.Null(reopened.Hint(reopened.Observe("Close report","app",[C(17,"Reports"),C(42,"Other")])));
            var raw = File.ReadAllText(path);
            Assert.DoesNotContain("Reports",raw);
            Assert.DoesNotContain("Open report",raw);
        }
        finally { Directory.Delete(Path.GetDirectoryName(path)!,true); }
    }
    [Fact] public void FailuresCounterbalanceAndUnverifiedChangesAreNotSuccess()
    {
        var path = NewPath();
        try
        {
            var store = new DesktopExperience(path);
            var ob = store.Observe("Open Reports","app",[C(1,"Reports")]);
            store.Record(ob,1,DesktopExperience.Outcome.Transition);
            Assert.Null(store.Hint(ob));
            store.Record(ob,1,DesktopExperience.Outcome.Transition);
            Assert.Contains("outcome unverified",store.Hint(ob));
            store.Record(ob,1,DesktopExperience.Outcome.Unchanged);
            store.Record(ob,1,DesktopExperience.Outcome.Unchanged);
            Assert.Contains("reconsider",store.Hint(ob));
            store.Record(ob,1,DesktopExperience.Outcome.Verified);
            Assert.Null(store.Hint(ob));
        }
        finally { Directory.Delete(Path.GetDirectoryName(path)!,true); }
    }
    [Fact] public void OnlyUniqueNativeNonSensitiveCandidatesAndResetInvalidatesPending()
    {
        var path = NewPath();
        var store = new DesktopExperience(path);
        var ob = store.Observe("Open report","app",[C(1,"Reports"),C(2,"Reports"),C(3,"Delete"),C(4,"Read","OCR"),C(5,"Selected","Button",true),C(6,"Options")]);
        Assert.NotNull(ob);
        Assert.Null(ob!.Identity(1)); Assert.Null(ob.Identity(2)); Assert.Null(ob.Identity(3)); Assert.Null(ob.Identity(4)); Assert.Null(ob.Identity(5)); Assert.NotNull(ob.Identity(6));
        Assert.Null(store.Observe("Enter password","app",[C(1,"Reports")]));
        store.Record(ob,6,DesktopExperience.Outcome.Verified);
        store.Clear();
        store.Record(ob,6,DesktopExperience.Outcome.Verified);
        Assert.Null(store.Hint(ob));
        Assert.False(File.Exists(path));
        store.Enabled = false;
        Assert.Null(store.Observe("Open report","app",[C(1,"Reports")]));
        store.Enabled = true;
        var newOb = store.Observe("Open report","app",[C(1,"Reports")]);
        Assert.Null(store.Hint(newOb));
        if (Directory.Exists(Path.GetDirectoryName(path))) Directory.Delete(Path.GetDirectoryName(path)!,true);
    }
    [Fact] public void TransfersOnlyAfterIndependentLayoutsAndRevokesOnCounterEvidence()
    {
        var path = NewPath();
        try
        {
            var store = new DesktopExperience(path);
            var a = store.Observe("Open Reports","app",[C(1,"Reports"),C(2,"A")],"first");
            var sameLayout = store.Observe("Open Reports","app",[C(3,"A"),C(7,"Reports")],"another title");
            var b = store.Observe("Open Reports","app",[C(10,"Reports"),C(11,"B")]);
            var c = store.Observe("Open Reports","app",[C(90,"Reports"),C(91,"C")]);
            store.Record(a,1,DesktopExperience.Outcome.Verified);
            store.Record(sameLayout,7,DesktopExperience.Outcome.Verified);
            Assert.Empty(store.Priorities(c)); // repeated same layout is not independent support
            store.Record(b,10,DesktopExperience.Outcome.Verified);
            Assert.Equal(1,store.Priorities(c)[90]);
            Assert.Contains("multiple different layouts",store.Hint(c));
            var control = new DesktopExperience(NewPath());
            Assert.Empty(control.Priorities(control.Observe("Open Reports","app",[C(90,"Reports"),C(91,"C")])));
            store.Enabled = false;
            Assert.Empty(store.Priorities(c));
            store.Enabled = true;
            c = store.Observe("Open Reports","app",[C(90,"Reports"),C(91,"C")]);
            store.Record(c,90,DesktopExperience.Outcome.Unchanged);
            store.Record(c,90,DesktopExperience.Outcome.Unchanged);
            var unseen = store.Observe("Open Reports","app",[C(50,"Reports"),C(51,"D")]);
            Assert.Empty(store.Priorities(unseen)); // contradictory observed outcome suspends transfer
            Assert.Contains("conflicting",store.Hint(unseen));
            Assert.Equal(-1,store.Priorities(c)[90]);
            store.Record(c,90,DesktopExperience.Outcome.Verified);
            Assert.Equal(1,store.Priorities(unseen)[50]); // new verified result repairs rule
        }
        finally { Directory.Delete(Path.GetDirectoryName(path)!,true); }
    }
    [Fact] public void HeldOutLayoutReplayChangesOnlyCandidatePriority()
    {
        var path = NewPath();
        try
        {
            var store = new DesktopExperience(path);
            // Fixed synthetic environment: independent final-state receipt identifies Reports.
            string goal = "Open report then verify Ready";
            for (int i = 0; i < 2; i++)
            {
                var training = store.Observe(goal,"app",[C(10,"Reports"),C(20,$"Training {i}")]);
                store.Record(training,10,DesktopExperience.Outcome.Verified);
            }
            var rng = new Random(1234);
            int withMemory = 0, cold = 0;
            for (int i = 0; i < 24; i++)
            {
                int correctId = rng.Next(1,6);
                var layout = Enumerable.Range(1,5).Select(id => C(id, id==correctId ? "Reports" : $"Heldout {i}-{id}")).ToArray();
                var observation = store.Observe(goal,"app",layout);
                var ranks = store.Priorities(observation);
                // Same deterministic fixture ranker on both arms, only memory is different.
                if (layout.OrderByDescending(x=>ranks.GetValueOrDefault(x.Id)).ThenBy(x=>x.Id).First().Id == correctId) withMemory++;
                if (layout[0].Id == correctId) cold++;
            }
            Assert.Equal(24,withMemory);
            Assert.True(cold < withMemory);
            var duplicate = store.Observe(goal,"app",[C(1,"Reports"),C(2,"Reports"),C(3,"New")]);
            Assert.Empty(store.Priorities(duplicate));
        }
        finally { Directory.Delete(Path.GetDirectoryName(path)!,true); }
    }
    [Fact] public void OnlyExplicitFinalReceiptIsProof()
    {
        Assert.Equal("Ready",DesktopExperience.FinalEvidence("Open reports then verify Ready"));
        Assert.Equal("已就绪",DesktopExperience.FinalEvidence("打开报告然后验证“已就绪”"));
        Assert.Null(DesktopExperience.FinalEvidence("Scroll until the bottom"));
        Assert.Null(DesktopExperience.FinalEvidence("Verify that the page looks correct"));
    }
    [Fact] public void CorruptStorageFailsOpenWithoutLearning()
    {
        var path = NewPath(); Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        try
        {
            File.WriteAllText(path,"not json");
            var store = new DesktopExperience(path);
            var ob = store.Observe("Open report","app",[C(1,"Reports")]);
            Assert.Null(store.Hint(ob));
            store.Record(ob,1,DesktopExperience.Outcome.Verified);
            Assert.Contains("verified task",store.Hint(ob));
        }
        finally { Directory.Delete(Path.GetDirectoryName(path)!,true); }
    }
}
