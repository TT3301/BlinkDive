namespace BlinkDive;

/// <summary>A partial Find owns the current utterance. A reordered or
/// reclassified final transcription may never promote it to a click.</summary>
internal sealed class SpeechGuidanceGuard
{
    private bool readOnly;

    internal Command? Accept(string words, Command command)
    {
        if (command.Kind == Operation.Stop) return command;
        bool explicitGuidance = Command.StartsWithGuidance(words);
        readOnly |= explicitGuidance;
        if (!readOnly) return command;
        return explicitGuidance && command.Kind == Operation.Find && command.Text.Length != 0 ? command : null;
    }
}
