namespace BlinkDive;

// Read the standard light 4x4 board from visible pixels only. No browser internals or saved game state.
internal sealed class TileBoard : IArrowTask<int[]>
{
    internal static bool ContinuesPlay(string speech) =>
        System.Text.RegularExpressions.Regex.IsMatch(speech.Trim(),
            @"(?i)^(?:please )?(?:keep playing|continue playing|keep going|continue)(?: until (?:the game ends|game over|the game is over))?[.!]?$");

    internal static bool Requested(string goal) =>
        System.Text.RegularExpressions.Regex.IsMatch(goal,
            @"(?i)^\s*(?:please\s+)?(?:play|keep playing)\s+(?:the game\s+)?(?:20[ -]?48|twenty forty[- ]eight)\b") &&
        !System.Text.RegularExpressions.Regex.IsMatch(goal, @"(?i)\b(?:once|single|one move|only|don't|stop|pause)\b");

    internal static int[]? Read(Vision.Frame frame)
    {
        int w = frame.Width, h = frame.Height;
        if (w < 180 || h < 180) return null;
        bool Grid(int x, int y)
        {
            int i = 4 * (y * w + x);
            // Golden tiles cast a yellow halo onto neighbouring dividers.
            int r = frame.Pixels[i + 2], g = frame.Pixels[i + 1], b = frame.Pixels[i];
            return r is >= 132 and <= 195 &&
                   g is >= 118 and <= 170 &&
                   b is >= 70 and <= 132;
        }

        // The central divider runs through the whole board, even when full.
        int cx = w / 2, top = 0, size = 0;
        for (int y = 0; y < h; y++)
        {
            if (!Grid(cx, y)) continue;
            int start = y;
            while (y < h && Grid(cx, y)) y++;
            if (y - start > size) (top, size) = (start, y - start);
        }
        if (size < 175 || size > w) return null;
        int left = cx - size / 2;
        double pitch = size / 4.1;
        var cells = new int[16];
        for (int row = 0; row < 4; row++)
        for (int col = 0; col < 4; col++)
        {
            int x = left + (int)((col + 0.25) * pitch);
            // The upper highlight of a 512 is almost identical to a 256.
            // Sample below the digits, away from both the highlight and inset rim.
            int y = top + (int)((row + 0.74) * pitch);
            if (!Grid(left + (int)((col + 0.05) * pitch), y) ||
                !Grid(x, top + (int)((row + 0.05) * pitch)) || Grid(x, y)) return null;
            int i = 4 * (y * w + x);
            int r = frame.Pixels[i + 2], g = frame.Pixels[i + 1], b = frame.Pixels[i];
            if (Math.Abs(r - 185) < 7 && Math.Abs(g - 172) < 7 && Math.Abs(b - 151) < 7) continue;
            if (r < 190 || r < b) return null;
            int rank = Rank(r, g, b);
            if (rank == 0) return null;
            cells[row * 4 + col] = rank;
        }
        return cells.Count(c => c != 0) >= 2 ? cells : null;
    }


    // Reference colours for the light theme. Compare with the closest swatch
    // to account for different display profiles and subpixel rounding.
    private static readonly (int R, int G, int B)[] Palette =
    [
        (236,228,218), (232,217,183), (235,176,119), (238,145,96),
        (237,119,96), (237,93,63), (237,209,97), (237,206,82),
        (239,201,68), (237,196,49), (237,190,33)
    ];

    private static int Rank(int r, int g, int b)
    {
        int best = 36 * 36, rank = 0;
        for (int i = 0; i < Palette.Length; i++)
        {
            var color = Palette[i];
            int dr = r - color.R, dg = g - color.G, db = b - color.B;
            int distance = dr * dr + dg * dg + db * db;
            if (distance < best) (best, rank) = (distance, i + 1);
        }
        return rank;
    }

    internal static bool ProjectedWin(int[] before, string key)
    {
        ulong projected = TileSearch.Project(before, key);
        return Enumerable.Range(0, 16).Any(i => ((projected >> (4 * i)) & 15) >= 11);
    }
    internal static bool WinLabel(string label) =>
        label.Trim().TrimEnd('!', '！', '.', '。').Equals("You win", StringComparison.OrdinalIgnoreCase) ||
        label.Trim().TrimEnd('!', '！', '.', '。').Equals("You won", StringComparison.OrdinalIgnoreCase);

    public string Name => "2048";
    public int[]? Observe(Vision.Frame frame) => Read(frame);
    public string? Completion(int[] state) => state.Contains(11) ? "You won! Reached 2048." : null;
    public string? Decide(int[] state, string? preference, CancellationToken token) =>
        TileSearch.Choose(state, preference, token);

    // Require the exact observed slide plus one spawn. For adjacent shades of
    // yellow, resolve the rank from the verified merge instead of the glow.
    public bool Advanced(int[] before, string key, int[] after)
    {
        ulong expected = TileSearch.Project(before, key);
        int spawns = 0;
        for (int i = 0; i < 16; i++)
        {
            int rank = (int)(expected >> (4 * i)) & 15;
            if (rank == after[i]) continue;
            if (rank == 0 && after[i] is 1 or 2) spawns++;
            else if (rank >= 7 && after[i] >= 7 && Math.Abs(rank - after[i]) == 1) after[i] = rank;
            else return false;
        }
        return spawns == 1;
    }
}
