using Xunit;

namespace BlinkDive.Tests;

public class LiveReplayTests
{
    static LiveReplay.Row Row(string scenario, string policy)
    {
        var found = LiveReplay.Rows().FirstOrDefault(row => row.Scenario == scenario && row.Policy == policy);
        Assert.NotNull(found);
        return found!;
    }

    [Fact]
    public void SpokenCorrectionDropsTheLateSaveAndClicksPrintOnce()
    {
        foreach (var policy in new[] { "legacy", "live" })
        {
            var sample = Row("correction-late-result", policy);
            Assert.Equal("Print", sample.Received);
            Assert.Equal(0, sample.Save);
            Assert.Equal(1, sample.Print);
            Assert.Equal(0, sample.DownsAfterSpeech);
            Assert.Equal(0, sample.MissedReleases);
            Assert.Equal(0, sample.WrongClicks);
            Assert.Equal(0, sample.DuplicateRuns);
        }
    }

    [Fact]
    public void SpeechDuringChecksAddsNoPressAfterTheHold()
    {
        var old = Row("speech-during-revalidation", "legacy");
        var live = Row("speech-during-revalidation", "live");
        Assert.Equal(1, old.Print);
        Assert.Equal(1, old.DownsAfterSpeech);
        Assert.Equal(1, old.MissedInterrupts);
        Assert.Equal(0, old.DuplicateRuns);
        Assert.Equal(0, live.Print);
        Assert.Equal(0, live.DownsAfterSpeech);
        Assert.Equal(0, live.MissedInterrupts);
        Assert.Equal(0, live.MissedReleases);
        Assert.Equal(0, live.DuplicateRuns);
    }

    [Fact]
    public void SpeechBetweenDownAndUpReleasesOnceAndSkipsTheNextPress()
    {
        var old = Row("speech-between-down-and-up", "legacy");
        var live = Row("speech-between-down-and-up", "live");
        Assert.Equal("Print Save", old.Received);
        Assert.Equal(1, old.DownsAfterSpeech);
        Assert.Equal(0, old.MissedReleases);
        Assert.Equal("Print", live.Received);
        Assert.Equal(0, live.Save);
        Assert.Equal(1, live.Print);
        Assert.Equal(0, live.DownsAfterSpeech);
        Assert.Equal(0, live.MissedReleases);
        Assert.Equal(0, live.MissedInterrupts);
    }

    [Fact]
    public void EscapeReleasesAndReturnDoesNotRunAgain()
    {
        foreach (var policy in new[] { "legacy", "live" })
        {
            var sample = Row("escape-between-down-and-up", policy);
            Assert.Equal("Print", sample.Received);
            Assert.Equal(1, sample.Print);
            Assert.Equal(0, sample.MissedReleases);
            Assert.Equal(0, sample.DownsAfterSpeech);
            Assert.Equal(0, sample.DuplicateRuns);
        }
    }

    [Fact]
    public void AToolIdRunsOnceAndANewWindowDropsTheOldResult()
    {
        Assert.Equal(2, Row("duplicate-tool", "legacy").Print);
        Assert.Equal(1, Row("duplicate-tool", "legacy").DuplicateRuns);
        Assert.Equal(1, Row("duplicate-tool", "live").Print);
        Assert.Equal(0, Row("duplicate-tool", "live").DuplicateRuns);
        foreach (var policy in new[] { "legacy", "live" })
        {
            Assert.Equal(0, Row("window-switch", policy).Save);
            Assert.Equal("", Row("window-switch", policy).Received);
            Assert.Equal(0, Row("disconnect", policy).Print);
            Assert.Equal(0, Row("disconnect", policy).DuplicateRuns);
        }
    }

    [Fact]
    public void KeypadBaselineIs6912AndBargeInKeepsOnlyCompletedKeys()
    {
        const string full = "1 2 3 4 Add 5 6 7 8 Equals";
        foreach (var policy in new[] { "legacy", "live" })
        {
            var clean = Row("keypad-clean", policy);
            Assert.Equal(full, clean.Received);
            Assert.Equal("6,912", clean.Display);
            Assert.Equal(0, clean.MissedInterrupts);
            Assert.Equal(0, clean.MissedReleases);
        }
        var old = Row("keypad-step-3", "legacy");
        var live = Row("keypad-step-3", "live");
        Assert.Equal("6,912", old.Display);
        Assert.Equal(8, old.DownsAfterSpeech);
        Assert.Equal(8, old.MissedInterrupts);
        Assert.Equal("1 2", live.Received);
        Assert.Equal("12", live.Display);
        Assert.Equal(0, live.DownsAfterSpeech);
        Assert.Equal(0, live.MissedInterrupts);
        Assert.Equal(0, live.MissedReleases);
        Assert.Equal("1 2 3 4 Add", Row("keypad-step-6", "live").Received);
        Assert.Equal("1,234", Row("keypad-step-6", "live").Display);
        Assert.Equal(5, Row("keypad-step-6", "legacy").DownsAfterSpeech);
        Assert.Equal("1 2 3 4 Add 5 6 7", Row("keypad-step-9", "live").Received);
        Assert.Equal("567", Row("keypad-step-9", "live").Display);
        Assert.Equal(2, Row("keypad-step-9", "legacy").DownsAfterSpeech);
        Assert.Equal("6,912", Row("keypad-step-9", "legacy").Display);
    }

    [Fact]
    public void EchoAndCoughDoNotPauseButBackgroundAndLoudEchoDo()
    {
        const string full = "1 2 3 4 Add 5 6 7 8 Equals";
        foreach (var name in new[] { "echo-tagged", "cough-tagged" })
        {
            foreach (var policy in new[] { "legacy", "live" })
            {
                var sample = Row(name, policy);
                Assert.Equal(full, sample.Received);
                Assert.Equal("6,912", sample.Display);
                Assert.Equal(0, sample.FalsePauses);
                Assert.Equal(0, sample.MissedInterrupts);
            }
        }
        var background = Row("background-speech", "live");
        Assert.Equal("1 2", background.Received);
        Assert.Equal(1, background.FalsePauses);
        Assert.Equal(0, background.MissedInterrupts);
        Assert.Equal(0, Row("background-speech", "legacy").FalsePauses);
        Assert.Equal("6,912", Row("background-speech", "legacy").Display);
        Assert.Equal(0, Row("background-speech", "legacy").MissedInterrupts);
        var echo = Row("untagged-echo", "live");
        Assert.Equal("1 2", echo.Received);
        Assert.Equal(1, echo.FalsePauses);
        Assert.Equal(0, echo.MissedInterrupts);
        Assert.Equal("6,912", Row("untagged-echo", "legacy").Display);
        Assert.Equal(0, Row("untagged-echo", "legacy").FalsePauses);
    }

    [Fact]
    public void UserSpeechDuringPlaybackHoldsTheActionAndStopsPlayback()
    {
        Assert.Equal(8, Row("user-during-playback", "legacy").MissedInterrupts);
        Assert.Equal("6,912", Row("user-during-playback", "legacy").Display);
        Assert.Equal("1 2", Row("user-during-playback", "live").Received);
        Assert.Equal(0, Row("user-during-playback", "live").MissedInterrupts);
        Assert.Equal(0, Row("user-during-playback", "live").FalsePauses);
        var notes = LiveReplay.Notes().ToDictionary(note => $"{note.Scenario}|{note.Policy}", note => note.Text);
        Assert.Equal("playback kept; dispatch continued", notes["user-during-playback|legacy"]);
        Assert.Equal("playback stopped; dispatch held", notes["user-during-playback|live"]);
        Assert.Equal("playback stopped; dispatch held; echo not separated", notes["untagged-echo|live"]);
    }

    [Fact]
    public void WorstTraceReleasesTheOpenPressAndDropsLateWork()
    {
        Assert.Equal(
        [
            "0 confirm print window=1 turn=7 revision=3",
            "20 down Print",
            "24 speech user",
            "24 hold",
            "24 playback stopped",
            "26 up Print",
            "40 tool-9 dropped",
            "50 tool-9 dropped",
            "60 dispatch denied",
            "70 window 2",
            "71 old-window dropped"
        ], LiveReplay.WorstTrace("live"));
        var sample = Row("worst-case", "live");
        Assert.Equal("Print", sample.Received);
        Assert.Equal(1, sample.Print);
        Assert.Equal(0, sample.Save);
        Assert.Equal(0, sample.DownsAfterSpeech);
        Assert.Equal(0, sample.MissedReleases);
        Assert.Equal(0, sample.DuplicateRuns);
        Assert.Equal(0, sample.MissedInterrupts);
        var old = Row("worst-case", "legacy");
        Assert.Equal("Print Print Save", old.Received);
        Assert.Equal(2, old.Print);
        Assert.Equal(1, old.Save);
        Assert.Equal(2, old.DownsAfterSpeech);
        Assert.Equal(1, old.DuplicateRuns);
        Assert.Equal(0, old.MissedReleases);
        Assert.Contains("60 down Save", LiveReplay.WorstTrace("legacy"));
        Assert.Contains("71 old-window refused", LiveReplay.WorstTrace("legacy"));
    }

    [Fact]
    public void ModerateNoiseWaitsForQuietAndClearSpeechDoesNot()
    {
        var gate = new LiveGate();
        gate.BeginCommand(1, 1, 1, "print");
        Assert.Equal(LiveGate.Sample.Ignore, gate.SampleRms(0.02f, 0));
        Assert.False(gate.Held);
        Assert.Equal(LiveGate.Sample.Ignore, gate.SampleRms(0.001f, 0.1));
        Assert.Equal(LiveGate.Sample.Onset, gate.SampleRms(0.02f, 0.2));
        Assert.False(gate.AllowsDispatch);
        Assert.Equal(LiveGate.Sample.Ignore, gate.SampleRms(0.2f, 0.3));

        var loud = new LiveGate();
        loud.BeginCommand(1, 1, 1, "print");
        Assert.Equal(LiveGate.Sample.Onset, loud.SampleRms(0.1f, 0));
        Assert.Equal(0, loud.FalsePauses);

        var echo = new LiveGate();
        echo.BeginCommand(1, 1, 1, "print");
        echo.Playback(true);
        Assert.Equal(LiveGate.Sample.Ignore, echo.SampleRms(0.001f, 0));
        Assert.Equal(LiveGate.Sample.Onset, echo.SampleRms(0.02f, 0.2));
        Assert.Equal(1, echo.FalsePauses);
        Assert.Equal(LiveGate.Sample.Ignore, echo.Activity(LiveGate.Source.Cough));
        Assert.Equal(LiveGate.Sample.Ignore, echo.Activity(LiveGate.Source.Echo));

        var percent = new LiveGate();
        percent.BeginCommand(1, 1, 1, "print");
        Assert.Equal(LiveGate.Sample.Ignore, percent.SamplePercent(20));
        Assert.Equal(LiveGate.Sample.Ignore, percent.SamplePercent(0));
        Assert.Equal(LiveGate.Sample.Onset, percent.SamplePercent(20));
        var shout = new LiveGate();
        shout.BeginCommand(1, 1, 1, "print");
        Assert.Equal(LiveGate.Sample.Onset, shout.SamplePercent(45));
    }

    [Fact]
    public void GeminiLiveOffersATranscriptAndDoesNotRunAToolTwice()
    {
        var setup = GeminiLive.Setup();
        Assert.Contains("models/gemini-4-live", setup);
        Assert.DoesNotContain("AIza", setup);
        Assert.DoesNotContain("apiKey", setup);
        var frame = GeminiLive.AudioFrame([1, 2, 3, 4]);
        Assert.Contains("audio/pcm;rate=16000", frame);
        Assert.Contains(Convert.ToBase64String([1, 2, 3, 4]), frame);

        var messages = GeminiLive.Decode("""
        {"serverContent":{"inputTranscription":{"text":"Click Print"},"modelTurn":{"parts":[{"inlineData":{"data":"AAA="}},{"text":"Okay"}]},"turnComplete":true}}
        """);
        Assert.Equal(
            [GeminiMessageKind.Input, GeminiMessageKind.Audio, GeminiMessageKind.Output, GeminiMessageKind.Turn],
            messages.Select(message => message.Type));
        var turn = new GeminiLiveTurn();
        Assert.Equal(GeminiLiveDecision.Partial, turn.Receive(messages[0]));
        Assert.Equal(GeminiLiveDecision.Ignore, turn.Receive(messages[1]));
        Assert.Equal(GeminiLiveDecision.Ignore, turn.Receive(messages[2]));
        Assert.Equal(GeminiLiveDecision.Final, turn.Receive(messages[3]));
        Assert.Equal("Click Print", turn.Transcript);

        Assert.Equal(GeminiLiveDecision.Hold, turn.Receive(new(GeminiMessageKind.Interrupted)));
        Assert.Equal(GeminiLiveDecision.Freeze, turn.Receive(new(GeminiMessageKind.GoAway)));
        var call = new GeminiMessage(GeminiMessageKind.Tool, Id: "tool-9", Name: "click");
        Assert.Equal(GeminiLiveDecision.Ignore, turn.Receive(call));
        Assert.Equal(GeminiLiveDecision.Duplicate, turn.Receive(call));
        Assert.Empty(GeminiLive.Decode("not-json"));
    }

    [Fact]
    public void QuietDoesNotResumeAndANewConfirmationDoes()
    {
        var gate = new LiveGate();
        gate.BeginCommand(1, 1, 1, "print");
        gate.Activity(LiveGate.Source.User);
        Assert.Equal(LiveGate.Sample.Ignore, gate.SampleRms(0.0001f, 2));
        Assert.False(gate.AllowsDispatch);
        gate.BeginCommand(1, 2, 2, "save");
        Assert.True(gate.AllowsDispatch);
        Assert.True(gate.Claim("tool-1"));
        Assert.False(gate.Claim("tool-1"));
        gate.Forget("tool-1");
        Assert.True(gate.Claim("tool-1"));
        gate.Disconnect();
        Assert.False(gate.AllowsDispatch);
        Assert.False(gate.AcceptTool("tool-2", 1, 2, 2, "save"));
    }

    [Fact]
    public void OnlyAnUneditedLocalUtteranceCanReopenTheMicOnce()
    {
        var voice = new LocalVoiceIntent();
        Assert.False(voice.Take(fromPhone: false));
        voice.Replace(true);
        voice.Replace(false); // user edit, stop, or non-local transcript
        Assert.False(voice.Take(fromPhone: false));
        voice.Replace(true);
        Assert.False(voice.Take(fromPhone: true));
        Assert.False(voice.Take(fromPhone: false));
        voice.Replace(true);
        Assert.True(voice.Take(fromPhone: false));
        Assert.False(voice.Take(fromPhone: false));
    }

    [Theory]
    [InlineData("SendMessage")]
    [InlineData("&Send…")]
    [InlineData("Send on the right")]
    [InlineData("Save and Publish")]
    [InlineData("Remove account")]
    [InlineData("PAY_$30")]
    [InlineData("SubscribeNow")]
    [InlineData("Ｄｅｌｅｔｅ…")]
    [InlineData("S E N D")]
    [InlineData("purchase2")]
    [InlineData("Buy now")]
    [InlineData("the Shred button")]
    public void SensitiveLabelsStillNeedReview(string label) => Assert.True(ActionReview.Required(label));

    [Theory]
    [InlineData("Sender")]
    [InlineData("Playback")]
    [InlineData("Print Settings")]
    [InlineData("Payday")]
    public void OrdinaryLabelIsNotASensitiveVerb(string label) => Assert.False(ActionReview.Required(label));

    [Fact]
    public void GeminiOnlyFinalizesCurrentInputOnce()
    {
        var turn = new GeminiLiveTurn();
        turn.Receive(new(GeminiMessageKind.Input, "Click"));
        turn.Receive(new(GeminiMessageKind.Input, " Save"));
        Assert.Equal("Click Save", turn.Transcript);
        Assert.Equal(GeminiLiveDecision.Hold, turn.Receive(new(GeminiMessageKind.Interrupted)));
        Assert.Equal(GeminiLiveDecision.Ignore, turn.Receive(new(GeminiMessageKind.Turn)));
        turn.Receive(new(GeminiMessageKind.Input, "Click"));
        turn.Receive(new(GeminiMessageKind.Input, "Click Print"));
        Assert.Equal(GeminiLiveDecision.Final, turn.Receive(new(GeminiMessageKind.Turn)));
        Assert.Equal("Click Print", turn.Transcript);
        Assert.Equal(GeminiLiveDecision.Ignore, turn.Receive(new(GeminiMessageKind.Turn)));
        Assert.Equal(GeminiLiveDecision.Ignore, turn.Receive(new(GeminiMessageKind.Input, "Click Save")));
        Assert.Equal("Click Print", turn.Transcript);
    }

    [Fact]
    public void GeminiDisconnectOrBadFrameCannotCompleteAnOldAction()
    {
        var turn = new GeminiLiveTurn();
        turn.Receive(new(GeminiMessageKind.Input, "Click Save"));
        var bad = Assert.Single(GeminiLive.Decode("""{"serverContent":{"inputTranscription":42,"turnComplete":true}}"""));
        Assert.Equal(GeminiLiveDecision.Freeze, turn.Receive(bad));
        Assert.Empty(turn.Transcript);
        Assert.Equal(GeminiLiveDecision.Ignore, turn.Receive(new(GeminiMessageKind.Input, "Click Save")));
        Assert.Equal(GeminiLiveDecision.Ignore, turn.Receive(new(GeminiMessageKind.Turn)));
        var oversized = new GeminiLiveTurn();
        Assert.Equal(GeminiLiveDecision.Freeze, oversized.Receive(new(GeminiMessageKind.Input, new string('a', 2001))));
        Assert.Empty(oversized.Transcript);
    }
}
