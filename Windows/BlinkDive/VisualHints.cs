namespace BlinkDive;

// Shape recognition is restricted to Find. A visual hint carries no input authority.
internal sealed class VisualHints(Vision.Frame frame)
{
    private int Light(int x, int y)
    {
        int index = 4 * (y * frame.Width + x);
        var pixels = frame.Pixels;
        return (pixels[index] + 2 * pixels[index + 1] + pixels[index + 2]) / 4;
    }

    public static IEnumerable<Rect> Locate(Vision.Frame frame, IReadOnlyList<Target> labels,
        FindHint hint, CancellationToken token)
    {
        var detector = new VisualHints(frame);
        if (hint.Shape == Glyph.CheckBox)
        {
            foreach (var box in detector.CheckBoxes(labels, hint.Label, token)) yield return box;
            yield break;
        }
        var rails = new List<(Rect Box, double Knob)>();
        foreach (var box in detector.Outlines(token))
        {
            var screen = box;
            screen.Offset(frame.Bounds.X, frame.Bounds.Y);
            if (hint.Shape == Glyph.Sliders)
            {
                if (detector.Rail(box) is not double knob) continue;
                // Components arrive top to bottom. Keep only possible neighbours.
                rails.RemoveAll(r => screen.Top - r.Box.Bottom > r.Box.Width);
                foreach (var rail in rails)
                {
                    if (Math.Abs(rail.Box.Left - screen.Left) > screen.Width * .12 ||
                        Math.Abs(rail.Box.Width - screen.Width) > screen.Width * .15 ||
                        Math.Abs(rail.Knob - knob) < .15) continue;
                    var pair = Rect.Union(rail.Box, screen);
                    if (pair.Height >= pair.Width * .65 && pair.Height <= pair.Width * 1.35)
                        yield return pair;
                }
                rails.Add((screen, knob));
                continue;
            }

            if (Math.Abs(box.Width - box.Height) > box.Width * .12) continue;
            if (hint.Shape == Glyph.Stop && detector.Square(box, filled: true) && detector.InButton(box))
                yield return screen;
        }
    }

    private List<Rect> CheckBoxes(IReadOnlyList<Target> labels, string label, CancellationToken token)
    {
        Target? exact = null;
        var prefixes = new List<Target>();
        foreach (var text in labels)
        {
            var key = Target.Key(text.Name);
            if (key == label)
            {
                if (exact != null) return [];
                exact = text;
            }
            else if (key.Length == label.Length + 2 && key[1] == ' ' && key[2..] == label)
                prefixes.Add(text);
        }
        if (exact == null && prefixes.Count == 0) return [];

        static bool Aligned(Rect square, Target caption) =>
            Math.Abs(square.Top + square.Height / 2 - caption.Center.Y) <= caption.Box.Height * .5 &&
            square.Width >= caption.Box.Height * .35 && square.Width <= caption.Box.Height * 2;

        bool HasOtherCaption(Target caption, Rect square, Rect row) =>
            labels.Any(t => t != caption && row.Contains(t.Center) && !square.Contains(t.Center));

        var matches = new List<Rect>();
        foreach (var box in Outlines(token))
        {
            if (Math.Abs(box.Width - box.Height) > box.Width * .12 || !Square(box, filled: false)) continue;
            var screen = box;
            screen.Offset(frame.Bounds.X, frame.Bounds.Y);
            // Treat a one-character OCR prefix as part of the glyph only where the outline overlaps it.
            foreach (var text in prefixes)
            {
                if (!Aligned(screen, text) || Math.Abs(screen.Left - text.Box.Left) > screen.Width * .25 ||
                    screen.Right >= text.Box.Right) continue;
                if (exact != null || matches.Count > 0 || HasOtherCaption(text, screen, Rect.Union(text.Box, screen)))
                    return [];
                matches.Add(screen);
            }
            if (exact == null || !Aligned(screen, exact) || screen.IntersectsWith(exact.Box)) continue;
            var row = Rect.Union(exact.Box, screen);
            if (HasOtherCaption(exact, screen, row)) continue;
            if (SharesRow(exact, screen, row, labels)) matches.Add(screen);
        }
        return matches;
    }

    private bool SharesRow(Target caption, Rect square, Rect row, IReadOnlyList<Target> labels)
    {
        var height = caption.Box.Height;
        var start = Math.Min(caption.Box.Right, square.Right);
        var end = Math.Max(caption.Box.Left, square.Left);
        // A distant trailing checkbox needs a nearby line spanning both columns.
        if (end - start > 3 * height && !labels.Any(t => t != caption &&
            Math.Abs(t.Center.Y - caption.Center.Y) <= 3 * height &&
            Math.Abs(t.Box.Left - row.Left) <= height && Math.Abs(t.Box.Right - row.Right) <= height))
            return false;

        // Reject panel dividers even when OCR sees only empty space.
        int left = (int)(start - frame.Bounds.X) + 2;
        int right = (int)(end - frame.Bounds.X) - 2;
        int y = (int)(caption.Center.Y - frame.Bounds.Y);
        // A softened edge can distribute its contrast across several pixels.
        for (int x = left + 1; x < right; x++)
        {
            int light = Light(x, y);
            for (int previous = Math.Max(left, x - 4); previous < x; previous++)
                if (Math.Abs(light - Light(previous, y)) >= 32) return false;
        }
        return true;
    }

    private IEnumerable<Rect> Outlines(CancellationToken token)
    {
        // A local contrast mask works with either polarity and different desktop themes.
        int stride = frame.Width + 2;
        var edges = new bool[stride * (frame.Height + 2)];
        for (int y = 1; y < frame.Height - 1; y++)
        {
            token.ThrowIfCancellationRequested();
            for (int x = 1; x < frame.Width - 1; x++)
            {
                if (Math.Abs(Light(x - 1, y) - Light(x + 1, y)) >= 32 ||
                    Math.Abs(Light(x, y - 1) - Light(x, y + 1)) >= 32)
                    edges[(y + 1) * stride + x + 1] = true;
            }
        }
        foreach (var (box, _) in Vision.Components(edges, stride, token))
        {
            if (box.Width is < 10 or > 130 || box.Height is < 5 or > 130 ||
                box.Left < 2 || box.Top < 2 || box.Right + 2 > frame.Width || box.Bottom + 2 > frame.Height)
                continue;
            yield return Rect.Inflate(box, -1, -1);
        }
    }

    private bool Square(Rect box, bool filled)
    {
        int x = (int)box.Left, y = (int)box.Top;
        int w = (int)box.Width, h = (int)box.Height;
        int background = Light(x - 2, y + h / 2);
        int center = Light(x + w / 2, y + h / 2);
        if (!filled && Math.Abs(center - background) >= 36) return false;
        // Bevelled checkboxes have a pale trailing edge against a lighter interior.
        bool ink(int px, int py)
        {
            int light = Light(px, py);
            return Math.Abs(light - background) >= 36 || (!filled && Math.Abs(light - center) >= 24);
        }

        // Require straight edges and either a clear interior or a solid square.
        for (int i = 2; i <= 8; i++)
        {
            int px = x + (w - 1) * i / 10, py = y + (h - 1) * i / 10;
            if (!(ink(px, y) || ink(px, y + 1)) || !(ink(px, y + h - 1) || ink(px, y + h - 2)) ||
                !(ink(x, py) || ink(x + 1, py)) || !(ink(x + w - 1, py) || ink(x + w - 2, py))) return false;
            if (i is >= 3 and <= 7 && (ink(px, y + h / 2) != filled || ink(x + w / 2, py) != filled))
                return false;
        }
        // Discard round indicators and squares containing artwork.
        for (int corner = 0; corner < 4; corner++)
        {
            int px = x + (corner % 2 == 0 ? w / 8 : w - 1 - w / 8);
            int edge = corner < 2 ? y : y + h - 1;
            int inward = corner < 2 ? 1 : -1;
            if (filled)
            {
                if (Math.Abs(Light(px, edge + inward * (h / 8)) - center) > 28) return false;
            }
            else if (!ink(px, edge) && !ink(px, edge + inward)) return false;
        }
        return true;
    }

    private bool InButton(Rect box)
    {
        // The glyph should be centred on a distinct, larger button surface.
        int x = (int)(box.Left + box.Width / 2), y = (int)(box.Top + box.Height / 2);
        int inner = (int)(box.Width * .75);
        int limit = Math.Min(Math.Min(x, frame.Width - 1 - x), Math.Min(y, frame.Height - 1 - y));
        if (inner >= limit) return false;
        var surface = Light(x - inner, y);
        bool onButton(int px, int py) => Math.Abs(Light(px, py) - surface) < 16;
        if (!onButton(x + inner, y) || !onButton(x, y - inner) || !onButton(x, y + inner)) return false;
        for (int r = inner + 1; r <= Math.Min(limit, box.Width * 2.5); r++)
            if (!onButton(x - r, y) && !onButton(x + r, y) && !onButton(x, y - r) && !onButton(x, y + r))
                return true;
        return false;
    }

    private double? Rail(Rect box)
    {
        if (box.Width < box.Height * 1.7 || box.Width > box.Height * 4.5) return null;
        int x = (int)box.Left, y = (int)box.Top;
        int w = (int)box.Width, h = (int)box.Height;
        int background = Light(x, y - 2);
        // A thin horizontal line with a thicker thumb partway along it.
        int first = w, last = -1, gaps = 0;
        for (int i = 0; i < w; i++)
        {
            bool top = Math.Abs(Light(x + i, y + 1) - background) >= 36;
            bool bottom = Math.Abs(Light(x + i, y + h - 2) - background) >= 36;
            if (top && bottom)
            {
                first = Math.Min(first, i);
                last = i;
            }
            if (Math.Abs(Light(x + i, y + h / 2) - background) < 36) gaps++;
        }
        if (gaps > w * .4 || first < 1 || last >= w - 1 || last - first < 1 || last - first > w * .6)
            return null;
        return (first + last) / (2.0 * w);
    }
}
