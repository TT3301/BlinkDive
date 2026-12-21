namespace BlinkDive;

internal static class VoiceWindowScope
{
    // Answers, Stop, App Launch, and URL Open do not require an already-open window;
    // window-local spoken actions still require a pinned front window.
    internal static bool Allows(Operation kind, bool sameOriginalWindow) =>
        kind is Operation.Ask or Operation.FollowUp or Operation.Stop or Operation.Launch or Operation.Open || sameOriginalWindow;
}
