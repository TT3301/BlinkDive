using Xunit;

namespace BlinkDive.Tests;

public class SpeechTests
{
    [Fact]
    public void PreviewFollowsTheCurrentControlsDuringAPause()
    {
        var turn = new SpeechTurn();
        Target save = new("Save", new(10, 10, 40, 20), "Button");
        var moved = save with { Box = new(100, 10, 40, 20) };
        turn.Receive("Click Save");
        Assert.Null(turn.Preview([]));
        Assert.Equal(save, turn.Preview([save]));
        Assert.Equal(moved, turn.Preview([moved]));
        Assert.Null(turn.Preview([save, moved]));
        Assert.Null(turn.Preview([]));
        Assert.Equal(save, turn.Preview([save]));
    }

    [Theory]
    [InlineData("Click Save actually")]
    [InlineData("Ask how to click Save")]
    [InlineData("Click Save then click Print")]
    [InlineData("Type Save")]
    [InlineData("Stop")]
    [InlineData("")]
    public void LateReadsCannotRestoreAWithdrawnPreview(string next)
    {
        var turn = new SpeechTurn();
        Target save = new("Save", new(10, 10, 40, 20), "Button");
        turn.Receive("Click Save");
        Assert.Equal(save, turn.Preview([save]));
        turn.Receive(next);
        Assert.Null(turn.Preview([save]));
    }

    [Fact]
    public async Task CorrectionDuringRefreshUsesTheLatestPhraseAndCancellationDropsLateReads()
    {
        var turn = new SpeechTurn();
        Target save = new("Save", new(10, 10, 40, 20), "Button");
        Target print = new("Print", new(100, 10, 40, 20), "Button");
        using var stop = new CancellationTokenSource(TimeSpan.FromSeconds(5));
        var started = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var read = new TaskCompletionSource<List<Target>>(TaskCreationOptions.RunContinuationsAsynchronously);
        var preview = new TaskCompletionSource<Target?>(TaskCreationOptions.RunContinuationsAsynchronously);
        var second = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var late = new TaskCompletionSource<List<Target>>(TaskCreationOptions.RunContinuationsAsynchronously);
        var tracking = turn.TrackAsync(_ =>
        {
            if (started.TrySetResult()) return read.Task;
            second.SetResult();
            return late.Task;
        }, (_, match) => preview.SetResult(match), stop.Token);
        Assert.False(started.Task.IsCompleted);
        turn.Receive("Click Save");
        await started.Task.WaitAsync(stop.Token);
        turn.Receive("Click Save actually Print");
        read.SetResult([save, print]);
        Assert.Equal(print, await preview.Task.WaitAsync(stop.Token));
        await second.Task.WaitAsync(stop.Token);
        stop.Cancel();
        late.SetResult([save]);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => tracking);
    }

    [Fact]
    public void PreviewUsesTheCorrectionEvenWhenTheReadStartedEarlier()
    {
        var turn = new SpeechTurn();
        Target save = new("Save", new(10, 10, 40, 20), "Button");
        Target print = new("Print", new(100, 10, 40, 20), "Button");
        turn.Receive("Click Save");
        turn.Receive("Click Save I mean Print");
        Assert.Null(turn.Preview([save]));
        Assert.Equal(print, turn.Preview([save, print]));
        Assert.Throws<InvalidOperationException>(() => turn.Receive("Click Save then scroll up"));
        Assert.Null(turn.Preview([save, print]));
    }

    [Fact]
    public void PartialCorrectionRevokesTheEarlierTarget()
    {
        var turn = new SpeechTurn();
        Assert.Equal("Save", turn.Receive("Click Save")?.Text);
        Assert.Null(turn.Receive("Click Save, actually"));
        Assert.Null(turn.Receive("Open Save"));
        Assert.Equal("Print", turn.Receive("Click Save, actually click Print")?.Text);
        Assert.Null(turn.Receive("Click Save"));
        Assert.Equal("Save", turn.Receive("Click Save, actually Print, I mean Save")?.Text);
    }

    [Fact]
    public void QuestionsNeverTurnIntoClicksDuringRecognition()
    {
        var turn = new SpeechTurn();
        Assert.Null(turn.Receive("Ask"));
        Assert.Equal(Operation.Ask, turn.Receive("Ask how to click Save")?.Kind);
        Assert.Null(turn.Receive("Click Save"));
        Assert.Equal(Operation.Stop, turn.Receive("Stop")?.Kind);
    }

    [Fact]
    public void CorrectionsFollowTheLastExplicitVerb()
    {
        Assert.Equal(new Command(Operation.Find, "Export"),
            new SpeechTurn().Receive("Click Save actually find Print I mean Export"));
        Assert.Equal(new Command(Operation.Click, "Export"),
            new SpeechTurn().Receive("Find Save actually click Print I mean Export"));
        Assert.Null(new SpeechTurn().Receive("actually"));
    }

    [Fact]
    public void ARevisedQuestionCannotBecomeAnAction()
    {
        var turn = new SpeechTurn();
        Assert.Equal(new Command(Operation.Ask, "what happens then should I click Print"),
            turn.Receive("Click Save actually ask what happens then should I click Print"));
        Assert.Null(turn.Receive("Click Print"));
        Assert.Equal(new Command(Operation.Ask, "what happens"),
            new SpeechTurn().Receive("Click Save actually ask why I mean what happens"));
    }

    [Fact]
    public void LowConfidenceRequiresTranscriptReview()
    {
        Assert.True(SpeechTurn.RequiresReview(0.39f));
        Assert.True(SpeechTurn.RequiresReview(float.NaN));
        Assert.False(SpeechTurn.RequiresReview(0.4f));
        Assert.False(SpeechTurn.RequiresReview(1));
    }

    [Fact]
    public void OnlyTheLatestUnambiguousRejectedTargetCanBeSuggested()
    {
        Target calendar = new("Calendar", new(10, 10, 40, 20), "Button");
        var turn = new SpeechTurn();
        Assert.Equal("Open Calendar", turn.ReviewSuggestion("Open Calendar", "open calendar", [calendar]));
        const string qualified = "Click Calendar button";
        Assert.Equal(qualified, turn.ReviewSuggestion(qualified, qualified, [calendar]));
        Assert.Null(turn.ReviewSuggestion(qualified, qualified, [calendar with { Role = "Hyperlink" }]));
        Assert.Null(turn.ReviewSuggestion("Open Calendar", "Open Calculator", [calendar]));
        Assert.Null(turn.ReviewSuggestion("Open Calendar", "Open Calendar", []));
        Assert.Null(turn.ReviewSuggestion("Type Calendar", "Type Calendar", [calendar]));
        Assert.Throws<InvalidOperationException>(() =>
            turn.ReviewSuggestion("Open Calendar", "Open Calendar", [calendar, calendar]));
        turn.Receive("Click Calendar actually");
        Assert.Null(turn.ReviewSuggestion("Open Calendar", "Open Calendar", [calendar]));
        turn.Receive("Ask how to open Calendar");
        Assert.Null(turn.ReviewSuggestion("Click Calendar", "Click Calendar", [calendar]));
    }

    [Fact]
    public void CheckWeakWordsAndDistinctNumberSequencesEvenWithHighPhraseConfidence()
    {
        Assert.True(SpeechTurn.RequiresReview(.92f, [.04f, .87f], "Open Calendar", []));
        Assert.True(SpeechTurn.RequiresReview(.92f, [.93f, .30f], "Click Help", []));
        Assert.True(SpeechTurn.RequiresReview(.92f, [.9f], "Click Project 12", ["Click Project 1 2"]));
        Assert.False(SpeechTurn.RequiresReview(.92f, [.9f], "Click Project 12", ["click project 12."]));
    }

    [Fact]
    public void LiteralCommandsSurviveDictation()
    {
        Assert.Equal("I mean", new SpeechTurn().Receive("Type I mean")?.Text);
        Assert.Equal(Operation.Stop, new SpeechTurn().Receive("Cancel")?.Kind);
        Assert.Equal("actually stop", new SpeechTurn().Receive("Type actually stop")?.Text);
        Assert.Equal("Cancel", new SpeechTurn().Receive("Click Cancel")?.Text);
    }
}
