using System.Windows;
using Xunit;

namespace BlinkDive.Tests;

public class ReviewTests
{
    private static readonly Target Settings = new("Settings", new Rect(10, 20, 60, 24), "Button");

    [Theory]
    [InlineData(-2560, -360, 1.00)]
    [InlineData(-2560, -360, 1.50)]
    [InlineData(1920, 1080, 2.00)]
    public void DockCenterUsesPhysicalMonitorOrigins(int x, int y, double dpi)
    {
        var area = new Rect(x, y, 1440, 850);
        var size = new Size(464 * dpi, 120 * dpi);
        var point = Bar.DefaultOverlayPosition(area, size, 8 * dpi);
        Assert.Equal(x + System.Math.Floor((1440 - size.Width) / 2), point.X);
        Assert.Equal(y + System.Math.Floor(8 * dpi), point.Y);
        Assert.True(area.Contains(new Rect(point, size)));
    }

    [Theory]
    [InlineData(1)]
    [InlineData(1.25)]
    [InlineData(1.5)]
    [InlineData(2)]
    public void FullHeightWindowsLeaveRoomForProgressOnTheSameDisplay(double scale)
    {
        var screen = new Rect(-1920, -360, 1920, 1080);
        var panel = new Size(464 * scale, 120 * scale);
        var window = new Rect(-1920, -360, 960, 1080);
        var position = Bar.OverlayPosition(screen, panel, window);
        Assert.NotNull(position);
        var bounds = new Rect(position.Value, panel);
        Assert.True(screen.Contains(bounds));
        Assert.False(bounds.IntersectsWith(window));
        Assert.Null(Bar.OverlayPosition(screen, panel, screen));
    }

    [Theory]
    [InlineData("Click Settings", true)]
    [InlineData("Click Delete", false)]
    [InlineData("Click Send", false)]
    [InlineData("Click the Send button", false)]
    [InlineData("Click SendMessage", false)]
    [InlineData("Click Remove", false)]
    [InlineData("Click Save then click Publish", false)]
    [InlineData("Follow Subscribe for 2 seconds", false)]
    [InlineData("Type Send Message", true)]
    [InlineData("Click Save then click Delete", false)]
    [InlineData("Click Settings then click Dark", false)]
    [InlineData("Task Click Settings then click Dark", false)]
    [InlineData("Local task Click Settings then click Dark", false)]
    [InlineData("Focus the search field", true)]
    [InlineData("Type a note", true)]
    [InlineData("Scroll down", true)]
    [InlineData("Follow blue square for 3 seconds", true)]
    [InlineData("Task Click Settings", false)]
    [InlineData("Find Settings", false)]
    [InlineData("Ask how to click Settings", false)]
    [InlineData("Stop", false)]
    public void OnlyCompleteLocalActionsCanSkipReview(string input, bool eligible)
    {
        var submitted = Command.Parse(input);
        Assert.False(submitted.CanRunDirectly(confirmBeforeRunning: true, requireInputReview: false));
        Assert.False(submitted.CanRunDirectly(confirmBeforeRunning: false, requireInputReview: true));
        Assert.Equal(eligible, submitted.CanRunDirectly(confirmBeforeRunning: false, requireInputReview: false));
    }

    [Theory]
    [InlineData("Find Settings actually click Delete")]
    [InlineData("Find Settings then click Dark")]
    [InlineData("Where's Settings I mean choose Dark")]
    public void GuidanceNeverBecomesAClick(string command) =>
        Assert.Equal(Operation.Find, Command.Parse(command).Kind);

    [Fact]
    public void VerifiedControlSequenceStaysInSubmittedWindow()
    {
        const string input = "Open Settings then choose Dark then verify Dark mode enabled";
        Assert.Null(DesktopAgent.TryParseCompositionalPlan(input));
        var command = Command.Parse(input);
        Assert.Equal(new[] { "Settings", "Dark" }, command.Steps);
        Assert.Equal("Dark mode enabled", command.Evidence);
        Assert.False(command.CanRunDirectly(false, false));
    }

    [Fact]
    public void ClickChainsUseLocalReviewAndMalformedChainsNeverReachModel()
    {
        foreach (var prefix in new[] { "Task ", "Local task ", "Local task: " })
        {
            var cmd = Command.Parse(prefix + "Click Settings then click Dark then verify Enabled");
            Assert.Equal(new[] { "Settings", "Dark" }, cmd.Steps);
            Assert.Equal("Enabled", cmd.Evidence);
            Assert.False(cmd.CanRunDirectly(false, false));
            Assert.Throws<InvalidOperationException>(() =>
                Command.Parse(prefix + "Click Settings then type draft"));
        }
    }

    [Fact]
    public void ResolvedControlCanOnlyIncreaseTheReviewRequirement()
    {
        var command = Command.Parse("Click Settings");
        Assert.False(command.CanRunDirectly(false, false, "Send"));
        Assert.False(command.CanRunDirectly(false, true, "Settings"));
        Assert.False(Command.Parse("Click Send").CanRunDirectly(false, false, "Settings"));
    }

    [Fact]
    public void ChineseCommandsKeepLatinSpacesAndDoNotTreatPrintAsTyping()
    {
        Assert.Equal(new Command(Operation.Click, "Save As"), Command.Parse("点击 Save As"));
        Assert.Equal(new Command(Operation.Click, "Corner"), Command.Parse("Click \"Corner\""));
        Assert.Equal(new Command(Operation.Type, "hello world"), Command.Parse("输入 hello world"));
        Assert.Equal(new Command(Operation.Click, "打印"), Command.Parse("打印"));
        Assert.Equal(Operation.Stop, Command.Parse("停止").Kind);
        Assert.Equal(new Command(Operation.Scroll, "down"), Command.Parse("向下滚动"));
        Assert.Equal("保存 then 打印", string.Join(" then ", Command.Parse("点击保存然后点击打印").Steps!));
    }

    [Fact]
    public void CorrectionReplacesTheActionButPreservesLiteralInput()
    {
        Assert.Equal(new Command(Operation.Click, "Print"), Command.Parse("Click Save, actually click Print"));
        Assert.Equal(new Command(Operation.Click, "Print"), Command.Parse("Click Save I mean Print"));
        Assert.Equal("Save then Print", Command.Parse("Type Save then Print").Text);
        Assert.Equal(" hello  ", Command.Parse("Please type  hello  ").Text);
        Assert.Equal(" ", Command.Parse("Type  ").Text);
        Assert.Throws<InvalidOperationException>(() => Command.Parse("Type "));
        Assert.Equal(Operation.FollowUp, Command.Parse("Follow up what changed?").Kind);
        Assert.Equal(60, Command.Parse("Follow blue square for 60 seconds").Seconds);
    }

    [Theory]
    [InlineData("Click Save then click SAVE.")]
    [InlineData("Click Save then type this")]
    [InlineData("Click Save then verify Save")]
    [InlineData("Click A then click B then click C then click D then click E then click F then click G")]
    public void RejectsInvalidSequences(string text) =>
        Assert.Throws<InvalidOperationException>(() => Command.Parse(text));

    [Fact]
    public void ExactLabelsTakePriorityOverRoleAndPositionHints()
    {
        var add = Settings with { Name = "Add" };
        var button = Settings with { Name = "Add button", Box = new(100, 30, 50, 18) };
        Assert.Equal(button, Review.First(Command.Parse("Click Add button"), [add, button]));
        Assert.Equal(add, Review.First(Command.Parse("Click Add button"), [add]));
        var left = button with { Name = "Add on the left" };
        Assert.Equal(left, Review.First(Command.Parse("Click Add on the left"), [add, left]));
    }

    [Fact]
    public void ExactCheckboxLabelsStillRequireAStateChange()
    {
        foreach (bool desired in new[] { true, false })
        {
            var name = desired ? "Turn on Notifications" : "Turn off Notifications";
            var command = Command.Parse(name);
            var box = Settings with { Name = name, Role = "CheckBox", Checked = desired };
            var other = box with { Name = "Notifications", Checked = !desired, Box = new(120, 20, 60, 24) };
            Assert.Throws<InvalidOperationException>(() => Review.First(command, [box, other]));
            Assert.Throws<InvalidOperationException>(() => Review.First(Command.Sequence([name], null), [box]));
            Assert.Throws<InvalidOperationException>(() => Review.First(command, [other with { Checked = desired }]));
            Assert.Throws<InvalidOperationException>(() => Review.First(command, [box with { Checked = null }]));
            var opposite = box with { Checked = !desired };
            Assert.Equal(opposite, Review.First(command, [opposite, other]));
            Assert.Equal(other, Review.First(command, [other]));
            Assert.Equal(box, Review.First(Command.Parse("Find " + name), [box]));
        }
    }

    [Fact]
    public void WorkflowRequiresNewTargetsAndEvidence()
    {
        var command = Command.Parse("Click Settings then click Dark then verify Dark mode enabled");
        Assert.Equal("Dark mode enabled", command.Evidence);
        Assert.Equal(Settings, Review.First(command, [Settings]));
        Assert.Throws<InvalidOperationException>(() => Review.First(command, [Settings, Settings with { Name = "Dark" }]));
        Assert.Throws<InvalidOperationException>(() => Review.First(command, [Settings,
            new("Dark mode enabled", new(180, 10, 20, 20), "Text")]));
    }

    [Fact]
    public void ParentRowsAreNotCompetingControls()
    {
        var row = new Target("Account", new(0, 0, 300, 60), "ListItem");
        var child = Settings with { ParentRow = row };
        Assert.Equal(child, Target.Resolve("Settings", [row, child]));
        Assert.Throws<InvalidOperationException>(() => Target.Resolve("Settings", [row, Settings]));
        var overlay = row with { Name = "Another row" };
        Assert.Throws<InvalidOperationException>(() => Target.Resolve("Settings", [row, child, overlay]));
    }

    [Fact]
    public void AmbiguousAndCoveredTargetsCannotBeClicked()
    {
        var other = Settings with { Box = new(100, 20, 60, 24) };
        Assert.Throws<InvalidOperationException>(() => Target.Resolve("Settings", [Settings, other]));
        Assert.Equal(other, Target.Resolve("Settings on the right", [Settings, other], literal: false));
        Assert.Throws<InvalidOperationException>(() => Target.Resolve("Settings", [Settings, Settings with { Name = "Other" }]));
        Assert.Null(Target.Resolve("Set", [Settings]));
        Assert.Equal(Settings, Target.Resolve("Set", [Settings], find: true));
        Assert.False(Settings.Matches(other));
        Assert.False(Settings.Matches(Settings with { Box = new(20, 20, 60, 24) }));
        Assert.False(Settings.Matches(Settings with { Id = "replaced" }));
        Assert.False(Settings.Matches(Settings with { Checked = true }));
        Assert.True(Settings.SameControl(Settings with { Box = new(80, 40, 60, 24) }));
        Assert.False(Settings.SameControl(Settings with { Checked = true }));
        Assert.False(Settings.SameControl(Settings with { Id = "replaced" }));
    }

    [Fact]
    public void ProjectNumbersMustKeepTheirWordBoundaries()
    {
        var project = Settings with { Name = "Project 12" };
        var other = project with { Name = "Project 1 2" };
        Assert.Null(Target.Resolve(project.Name, [other]));
        Assert.Equal(project, Target.Resolve("project  12.", [project]));
        Assert.Throws<InvalidOperationException>(() => Review.CheckHover(project, other));
        Assert.Throws<InvalidOperationException>(() => Review.CheckHover(project, project with { Name = "Project 12?" }));
    }

    [Fact]
    public void HoverMustPreserveTheReviewedControlAtTheClickPoint()
    {
        Review.CheckHover(Settings, Settings);
        foreach (var changed in new Target?[] { null, Settings with { Name = "Changed" },
                 Settings with { Checked = true }, Settings with { Id = "replacement" },
                 Settings with { Box = new(15, 20, 60, 24) } })
            Assert.Throws<InvalidOperationException>(() => Review.CheckHover(Settings, changed));
        var tiny = Settings with { Box = new(10, 20, 2, 2) };
        Assert.Throws<InvalidOperationException>(() => Review.CheckHover(tiny, tiny with { Box = new(13, 20, 2, 2) }));
    }

    private sealed class Clock : TimeProvider
    {
        public long Now { get; set; }
        public override long GetTimestamp() => Now;
    }

    [Fact]
    public void PreviewExpiresAtTwelveSeconds()
    {
        var clock = new Clock();
        var review = new Review(Command.Parse("Click Settings"), new(0, 0, new()), Settings, null, clock);
        Assert.False(review.ListenForCorrection);
        Assert.Equal(12, review.RemainingSeconds);
        clock.Now = clock.TimestampFrequency * 12 - 1;
        Assert.False(review.Expired);
        Assert.Equal(1, review.RemainingSeconds);
        clock.Now++;
        Assert.True(review.Expired);
        Assert.Equal(0, review.RemainingSeconds);
    }

    [Fact]
    public async Task FailedConfirmationIsConsumed()
    {
        var missing = new FrontWindow(0, 0, new());
        var review = new Review(Command.Parse("Click Settings"), missing, Settings, null);
        await Assert.ThrowsAsync<InvalidOperationException>(() => review.RunAsync(_ => { }, default));
        var error = await Assert.ThrowsAsync<InvalidOperationException>(() => review.RunAsync(_ => { }, default));
        Assert.Equal("Preview expired.", error.Message);
    }

    [Fact]
    public void OnlySolidSquaresMatchAndScreenOffsetsArePreserved()
    {
        var pixels = new byte[80 * 80 * 4];
        for (int x = 0; x < 20; x++)
            for (int y = 0; y < 20; y++) pixels[(y * 80 + x) * 4] = 230;
        var bounds = new Rect(-100, 50, 80, 80);
        Assert.Equal(new Rect(-100, 50, 20, 20), Assert.Single(Vision.Detect(pixels, bounds, "blue square", default)).Box);
        Assert.Empty(Vision.Detect(pixels, bounds, "red square", default));
        for (int y = 5; y < 15; y++) Array.Clear(pixels, y * 80 * 4, 80);
        Assert.Empty(Vision.Detect(pixels, bounds, "blue square", default));
    }

    [Fact]
    public void CodexRequiresFinalTextAndCompletedTurn()
    {
        const string message = """{"type":"item.completed","item":{"type":"agent_message","text":"Hello"}}""";
        const string done = "\n{\"type\":\"turn.completed\"}\n";
        Assert.Equal("Hello", Codex.ReadAnswer(message + done));
        Assert.Throws<InvalidOperationException>(() => Codex.ReadAnswer(message));
        Assert.Throws<InvalidOperationException>(() => Codex.ReadAnswer(message.Replace("agent_message", "command_execution") + done));
    }

    [Theory]
    [InlineData("""{"clicks":["Other"],"evidence":null}""")]
    [InlineData("""{"clicks":["Settings","Settings"],"evidence":null}""")]
    [InlineData("""{"clicks":["Settings"],"evidence":null,"type":"click"}""")]
    [InlineData("""{"clicks":["Settings"],"clicks":["Other"]}""")]
    public void PlansMustStartOnVisibleControlsAndUseOnlyClicks(string output) =>
        Assert.Throws<InvalidOperationException>(() => Codex.ParsePlan(output, ["Settings"]));

    [Fact]
    public void PlanReturnsAReviewableSequence()
    {
        var plan = Codex.ParsePlan("""{"clicks":["Settings","Dark"],"evidence":"Dark mode enabled"}""", ["Settings"]);
        Assert.Equal(Operation.Click, plan.Kind);
        Assert.Equal("Dark mode enabled", plan.Evidence);
        Assert.Equal(Settings, Review.First(plan, [Settings]));
    }
}
