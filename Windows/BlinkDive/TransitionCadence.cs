namespace BlinkDive;

// Count time already spent acquiring a fresh observation. Waiting another
// fixed interval after a slow UIA or OCR read only adds latency.
internal static class TransitionCadence
{
    internal static readonly TimeSpan Interval = TimeSpan.FromMilliseconds(50);

    internal static TimeSpan WaitAfter(TimeSpan started, TimeSpan now, TimeSpan deadline)
    {
        if (now >= deadline) return TimeSpan.Zero;
        TimeSpan wake = started + Interval;
        if (wake > deadline) wake = deadline;
        return wake > now ? wake - now : TimeSpan.Zero;
    }
}
