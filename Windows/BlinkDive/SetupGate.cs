namespace BlinkDive;

// Legacy Seen was also written on skip/close. Only an explicit final-step
// completion, with valid persisted local setup choices, unlocks the app.
internal static class SetupGate
{
    internal static bool CanFinish(bool inputSelected, bool inputVerified, bool privacyChosen, bool shortcutVerified, bool modelVerified, bool modelSkipped) =>
        inputSelected && inputVerified && privacyChosen && shortcutVerified && (modelVerified != modelSkipped);

    internal static bool RequiresGuide(int completed, int appLanguage, bool validShortcut) =>
        completed != 1 || appLanguage is < 0 or > 3 || !validShortcut;
}
