namespace BlinkDive;

// Four bits per tile, storing log2(value). Evaluate both horizontal and vertical
// lines, so a descending chain along either edge is preferable to a trapped peak.
internal static class TileSearch
{
    private static readonly ushort[] Forward = new ushort[65536];
    private static readonly ushort[] Backward = new ushort[65536];
    private static readonly double[] LineValue = new double[65536];
    private static readonly string[] Directions = ["down", "left", "right", "up"];

    static TileSearch()
    {
        for (int row = 0; row <= ushort.MaxValue; row++)
        {
            Forward[row] = Slide(row);
            Backward[row] = Reverse(Slide(Reverse(row)));
            double up = 0, down = 0, cost = 0;
            int gaps = 0, pairs = 0, previous = 0, lastPower = 0;
            for (int j = 0; j < 4; j++)
            {
                int tile = (row >> (4 * j)) & 15;
                if (tile == 0) gaps++;
                else
                {
                    if (previous == tile) pairs++;
                    previous = tile;
                }
                int power = tile * tile * tile * tile;
                if (j > 0)
                {
                    up += Math.Max(0, power - lastPower);
                    down += Math.Max(0, lastPower - power);
                }
                lastPower = power;
                cost += Math.Pow(tile, 3.5);
            }
            LineValue[row] = 285 * gaps + 680 * pairs - 45 * Math.Min(up, down) - 10 * cost;
        }
    }

    internal static ushort Slide(int row)
    {
        int result = 0, offset = 0, pending = 0;
        for (; row != 0; row >>= 4)
        {
            int tile = row & 15;
            if (tile == 0) continue;
            if (pending == 0) { pending = tile; continue; }
            bool merge = pending == tile;
            result |= (merge ? Math.Min(15, tile + 1) : pending) << offset;
            offset += 4;
            pending = merge ? 0 : tile;
        }
        return (ushort)(result | (pending << offset));
    }

    private static ushort Reverse(int r) =>
        (ushort)(((r & 15) << 12) | ((r & 240) << 4) | ((r >> 4) & 240) | (r >> 12));

    private static ulong Transpose(ulong grid)
    {
        // Exchange the two bits of row index with the two bits of column index.
        ulong swap = (grid ^ (grid >> 12)) & 0x0000F0F00000F0F0UL;
        grid ^= swap ^ (swap << 12);
        swap = (grid ^ (grid >> 24)) & 0x00000000FF00FF00UL;
        return grid ^ swap ^ (swap << 24);
    }

    private static ulong Move(ulong grid, int direction)
    {
        bool vertical = direction is 0 or 3;
        if (vertical) grid = Transpose(grid);
        var table = direction is 1 or 3 ? Forward : Backward;
        ulong moved = table[(ushort)grid] | ((ulong)table[(ushort)(grid >> 16)] << 16) |
            ((ulong)table[(ushort)(grid >> 32)] << 32) | ((ulong)table[(ushort)(grid >> 48)] << 48);
        return vertical ? Transpose(moved) : moved;
    }

    private static double Rows(ulong board) => LineValue[(ushort)board] + LineValue[(ushort)(board >> 16)] +
        LineValue[(ushort)(board >> 32)] + LineValue[(ushort)(board >> 48)];

    private static ulong Pack(int[] ranks)
    {
        ulong board = 0;
        for (int i = 0; i < 16; i++) board |= (ulong)ranks[i] << (i * 4);
        return board;
    }

    internal static ulong Project(int[] ranks, string key) => Move(Pack(ranks), Array.IndexOf(Directions, key));

    internal static string? Choose(int[] ranks, string? preferred, CancellationToken token)
    {
        ulong board = Pack(ranks);
        int depth = ranks.Count(x => x == 0) switch { >= 7 => 3, >= 4 => 4, _ => 5 };
        var cache = new Dictionary<(ulong, int), double>();
        double best = double.NegativeInfinity;
        string? choice = null;
        for (int d = 0; d < 4; d++)
        {
            ulong moved = Move(board, d);
            if (moved == board) continue;
            if (preferred == Directions[d]) return preferred;
            double score = Chance(moved, depth, 1);
            if (score > best) (best, choice) = (score, Directions[d]);
        }
        return choice;

        double Chance(ulong afterMove, int remaining, double probability)
        {
            token.ThrowIfCancellationRequested();
            if (remaining <= 1 || probability < 0.00015)
                return Rows(afterMove) + Rows(Transpose(afterMove));
            if (cache.TryGetValue((afterMove, remaining), out double known)) return known;
            int free = 0;
            for (int i = 0; i < 64; i += 4)
                if (((afterMove >> i) & 15) == 0) free++;
            double sum = 0;
            for (int i = 0; i < 64; i += 4)
            {
                if (((afterMove >> i) & 15) != 0) continue;
                // Estimate over every empty position and both possible spawns.
                for (int tile = 1; tile <= 2; tile++)
                {
                    double weight = (tile == 1 ? 0.9 : 0.1) / free;
                    ulong spawned = afterMove | ((ulong)tile << i);
                    double value = -2000000;
                    for (int d = 0; d < 4; d++)
                    {
                        ulong moved = Move(spawned, d);
                        if (moved != spawned)
                            value = Math.Max(value, Chance(moved, remaining - 1, probability * weight));
                    }
                    sum += weight * value;
                }
            }
            cache[(afterMove, remaining)] = sum;
            return sum;
        }
    }
}
