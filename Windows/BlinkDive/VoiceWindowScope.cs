namespace BlinkDive;

internal static class VoiceWindowScope
{
    // Answers and Stop do not act on the desktop; a spoken action must
    // have pinned a front window at the start of the capture.
    internal static bool Allows(Operation kind, bool sameOriginalWindow) =>
        kind is Operation.Ask or Operation.FollowUp or Operation.Stop || sameOriginalWindow;
}
