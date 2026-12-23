using Forms = System.Windows.Forms;

namespace BlinkDive;

internal static class DisplayLayout
{
    internal static Forms.Screen[] Ordered() => Forms.Screen.AllScreens
        .OrderByDescending(s => s.Primary).ThenBy(s => s.Bounds.Left).ThenBy(s => s.Bounds.Top)
        .ThenBy(s => s.DeviceName, StringComparer.Ordinal).ToArray();

    internal static Rect Bounds(Forms.Screen screen) => new(screen.Bounds.X, screen.Bounds.Y, screen.Bounds.Width, screen.Bounds.Height);

    internal static int? Number(Rect window)
    {
        var displays = Ordered();
        return Number(window, displays.Select(Bounds).ToArray());
    }

    internal static int? Number(Rect window, IReadOnlyList<Rect> displays)
    {
        int? result = null;
        double area = 0;
        for (int i = 0; i < displays.Count; i++)
        {
            var overlap = Rect.Intersect(window, displays[i]);
            if (!overlap.IsEmpty && overlap.Width * overlap.Height > area)
            {
                area = overlap.Width * overlap.Height;
                result = i + 1;
            }
        }
        return result;
    }

    internal static bool Contains(Point p) => Contains(p, Ordered().Select(Bounds).ToArray());
    internal static bool Contains(Point p, IReadOnlyList<Rect> displays) => displays.Any(d => d.Contains(p));

    internal static Rect VisibleBounds(Rect window)
    {
        Rect visible = Rect.Empty;
        foreach (var display in Ordered())
        {
            Rect overlap = Rect.Intersect(window, Bounds(display));
            if (!overlap.IsEmpty) visible.Union(overlap);
        }
        return visible;
    }
}
