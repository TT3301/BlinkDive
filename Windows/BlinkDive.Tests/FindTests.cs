using System.Windows;
using Xunit;

namespace BlinkDive.Tests;

public class FindTests
{
    [Theory]
    [InlineData("Stop icon", "STOP", "Visual", "ListItem")]
    [InlineData("Downloads tab", "Downloads", "OCR", "Text")]
    public void DescribedFindKeepsHintsInsideRowsAndStaticText(string query, string name, string role, string container)
    {
        var find = Command.Parse("Find " + query);
        var word = new Target(name, new Rect(40, 50, 90, 20), role);
        var parent = new Target(container == "Text" ? name : "Recording", new Rect(10, 40, 180, 40), container);
        var controls = new List<Target> { parent };
        FrontWindow.AddWords(find, controls, [word]);
        Assert.Equal(word, Review.First(find, controls));
        controls = [parent];
        FrontWindow.AddWords(Command.Parse("Click " + query), controls, [word]);
        Assert.Equal(parent, Assert.Single(controls));
    }

    [Theory]
    [InlineData("the Downloads tab", "Downloads", "TabItem")]
    [InlineData("Account link", "Account", "Hyperlink")]
    [InlineData("Preview button", "Preview", "Button")]
    public void FindUsesNativeRolesOrOcrWithoutGrantingClicks(string query, string label, string role)
    {
        var control = new Target(label, new Rect(40, 50, 90, 20), role);
        var text = control with { Role = "OCR" };
        var find = Command.Parse("Find " + query);
        Assert.Equal(control, Review.First(find, [control, control with { Role = "Edit" }]));
        Assert.Equal(text, Review.First(find, [text]));
        Assert.Throws<InvalidOperationException>(() => Review.First(Command.Parse("Click " + query), [text]));
        var literal = text with { Name = query };
        Assert.Equal(literal, Review.First(find, [control, literal]));
        Assert.Throws<InvalidOperationException>(() => Review.First(find, [text, text with { Id = "other" }]));
    }

    [Fact]
    public void CheckBoxDescriptionRequiresTheControlRatherThanItsCaption()
    {
        var caption = new Target("Show hints", new Rect(180, 70, 80, 20), "OCR");
        var check = new Target("Show hints", new Rect(145, 70, 20, 20), "CheckBox");
        var find = Command.Parse("Find Show hints checkbox");
        Assert.Equal(check, Review.First(find, [caption, check]));
        Assert.Throws<InvalidOperationException>(() => Review.First(find, [caption]));
    }

    [Fact]
    public void OcrDescriptionsDoNotMatchUnrelatedTextOrAuthorizeInput()
    {
        var text = new Target("Use custom settings", new Rect(0, 0, 104, 20), "OCR");
        Assert.Throws<InvalidOperationException>(() => Review.First(Command.Parse("Find settings button"), [text]));
        var visual = text with { Role = "Visual", Name = "Stop icon" };
        Assert.Equal(visual, Review.First(Command.Parse("Find Stop icon"), [visual]));
        Assert.Throws<InvalidOperationException>(() => Review.First(Command.Parse("Click Stop icon"), [visual]));
        Assert.Throws<InvalidOperationException>(() => Review.First(Command.Sequence(["Stop icon"], null), [visual]));
    }

    private static Vision.Frame Image() => new(new Rect(-300, 12, 240, 120), new byte[240 * 120 * 4]);

    private static void Paint(Vision.Frame frame, int left, int top, int width, int height, byte shade)
    {
        for (var y = top; y < top + height; y++)
            for (var x = left; x < left + width; x++)
                Array.Fill(frame.Pixels, shade, 4 * (y * frame.Width + x), 3);
    }

    [Fact]
    public void FindsAnOutlineOnEitherSideOfAnUnambiguousCaption()
    {
        var frame = Image();
        var hint = FindHint.Parse("Show ruler check box")!;
        var caption = new Target("Show ruler", new Rect(-210, 42, 75, 16), "OCR");
        Paint(frame, 40, 30, 16, 16, 220);
        Paint(frame, 41, 31, 14, 14, 0);
        Paint(frame, 40, 60, 16, 16, 220);
        Paint(frame, 41, 61, 14, 14, 0);
        Assert.Equal(new Rect(-260, 42, 16, 16), Assert.Single(VisualHints.Locate(frame, [caption], hint, default)));
        Assert.Empty(VisualHints.Locate(frame, [caption, caption], hint, default));
        var other = caption with { Name = "Other", Box = new Rect(-240, 42, 25, 16) };
        Assert.Empty(VisualHints.Locate(frame, [caption, other], hint, default));
        Paint(frame, 190, 30, 16, 16, 220);
        Paint(frame, 191, 31, 14, 14, 0);
        Assert.Equal(2, VisualHints.Locate(frame, [caption], hint, default).Count());
    }

    [Fact]
    public void ClassicCheckboxCanOverlapAnOcrPrefixOnlyAtItsLeadingEdge()
    {
        var frame = Image();
        var hint = FindHint.Parse("Show captions checkbox")!;
        Paint(frame, 0, 0, frame.Width, frame.Height, 240);
        Paint(frame, 28, 30, 13, 13, 255);
        Paint(frame, 28, 30, 12, 12, 160);
        Paint(frame, 29, 31, 11, 11, 227);
        Paint(frame, 29, 31, 10, 10, 105);
        Paint(frame, 30, 32, 9, 9, 255);
        var line = new Target("r Show captions", new Rect(-272, 42, 120, 16), "OCR");
        var expected = new Rect(-272, 42, 12, 12);
        Assert.Equal(expected, Assert.Single(VisualHints.Locate(frame, [line], hint, default)));
        var intervening = new Target("Other", new Rect(-254, 42, 28, 16), "OCR");
        Assert.Empty(VisualHints.Locate(frame, [line, intervening], hint, default));
        var separate = line with { Box = new Rect(-254, 48, 120, 32) };
        Assert.Empty(VisualHints.Locate(frame, [separate], hint, default));
        var caption = separate with { Name = "Show captions" };
        Assert.Equal(expected, Assert.Single(VisualHints.Locate(frame, [caption], hint, default)));
        Assert.Empty(VisualHints.Locate(frame, [line, caption], hint, default));
        var unrelated = line with { Name = "A Show captions", Box = new Rect(-254, 90, 120, 16) };
        Assert.Equal(expected, Assert.Single(VisualHints.Locate(frame, [unrelated, caption], hint, default)));
    }

    [Fact]
    public void TintedCheckboxRetainsItsOuterContrast()
    {
        var frame = Image();
        var caption = new Target("Show ruler", new Rect(-210, 42, 75, 16), "OCR");
        var hint = FindHint.Parse("Show ruler checkbox")!;
        Paint(frame, 40, 30, 16, 16, 48);
        Assert.Empty(VisualHints.Locate(frame, [caption], hint, default));
        Paint(frame, 41, 31, 14, 14, 30);
        Assert.Single(VisualHints.Locate(frame, [caption], hint, default));
    }

    [Fact]
    public void SmoothGradientBetweenOutlineAndCaptionIsNotADivider()
    {
        var frame = Image();
        for (int x = 0; x < frame.Width; x++)
            Paint(frame, x, 0, 1, frame.Height, (byte)Math.Clamp(2 * (x - 57), 0, 100));
        Paint(frame, 40, 30, 16, 16, 220);
        Paint(frame, 41, 31, 14, 14, 0);
        var caption = new Target("Show ruler", new Rect(-210, 42, 75, 16), "OCR");
        var hint = FindHint.Parse("Show ruler checkbox")!;
        Assert.Single(VisualHints.Locate(frame, [caption], hint, default));
        Paint(frame, 74, 0, 3, frame.Height, 56);
        Paint(frame, 75, 0, 1, frame.Height, 76);
        Assert.Empty(VisualHints.Locate(frame, [caption], hint, default));
        Paint(frame, 75, 0, 1, frame.Height, 160);
        Assert.Empty(VisualHints.Locate(frame, [caption], hint, default));
    }

    [Fact]
    public void DistantOutlineNeedsEvidenceOfASharedPanel()
    {
        var frame = Image();
        var hint = FindHint.Parse("Show ruler checkbox")!;
        var caption = new Target("Show ruler", new Rect(-290, 42, 75, 16), "OCR");
        Paint(frame, 210, 30, 16, 16, 220);
        Paint(frame, 211, 31, 14, 14, 0);
        Assert.Empty(VisualHints.Locate(frame, [caption], hint, default));
        var detail = new Target("Show measurements above the page", new Rect(-290, 70, 216, 16), "OCR");
        Assert.Single(VisualHints.Locate(frame, [caption, detail], hint, default));
        Paint(frame, 125, 0, 1, 120, 160);
        Assert.Empty(VisualHints.Locate(frame, [caption, detail], hint, default));
    }

    [Fact]
    public void OnlyASquareInsideAButtonLooksLikeStop()
    {
        var frame = Image();
        var hint = FindHint.Parse("the stop icon")!;
        Paint(frame, 30, 30, 16, 16, 230);
        Assert.Empty(VisualHints.Locate(frame, [], hint, default));
        Paint(frame, 15, 15, 46, 46, 60);
        Paint(frame, 30, 30, 16, 16, 230);
        Assert.Equal(new Rect(-270, 42, 16, 16), Assert.Single(VisualHints.Locate(frame, [], hint, default)));
        Assert.Throws<OperationCanceledException>(() => VisualHints.Locate(frame, [], hint, new(true)).ToList());
    }

    [Fact]
    public async Task PositionSelectsBetweenDetectedIcons()
    {
        var frame = Image();
        var left = Command.Parse("Find stop icon on the left");
        var right = Command.Parse("Find stop icon at the right");
        Paint(frame, 15, 15, 46, 46, 60);
        Paint(frame, 30, 30, 16, 16, 230);
        var one = await Vision.ReadAsync(frame, left, default);
        Assert.Throws<InvalidOperationException>(() => Review.First(left, one));
        Paint(frame, 155, 15, 46, 46, 60);
        Paint(frame, 170, 30, 16, 16, 230);
        var both = await Vision.ReadAsync(frame, left, default);
        Assert.Equal(new Rect(-270, 42, 16, 16), Review.First(left, both).Box);
        Assert.Equal(new Rect(-130, 42, 16, 16), Review.First(right, both).Box);
        Assert.Throws<InvalidOperationException>(() => Review.First(Command.Parse("Find stop icon"), both));
        Assert.Throws<InvalidOperationException>(() => Review.First(Command.Parse("Click Stop"), both));
    }

    [Fact]
    public void SlidersNeedTwoAlignedRailsWithDistinctKnobs()
    {
        var frame = Image();
        var hint = FindHint.Parse("Sliders icon")!;
        Paint(frame, 40, 30, 28, 2, 190);
        Paint(frame, 44, 26, 10, 10, 190);
        Paint(frame, 40, 46, 28, 2, 190);
        Assert.Empty(VisualHints.Locate(frame, [], hint, default));
        Paint(frame, 54, 42, 10, 10, 190);
        Assert.Equal(new Rect(-260, 38, 28, 26), Assert.Single(VisualHints.Locate(frame, [], hint, default)));
    }
}
