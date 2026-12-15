using System.Globalization;
using System.Speech.Recognition;
using System.Text.RegularExpressions;

namespace BlinkDive;

internal sealed class SpeechTurn
{
    private static readonly Regex Correction = new(@"\b(?:actually|i mean)\b",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);
    private readonly Dictionary<string, int> discarded = new();
    private bool asking;

    public Command? Receive(string words)
    {
        if (string.IsNullOrWhiteSpace(words)) return null;
        var commandText = words.TrimStart();
        if (Regex.IsMatch(commandText, @"^(?:please[,\s]+)?type ", RegexOptions.IgnoreCase))
            return asking ? null : Command.Parse(words);
        var parts = Correction.Split(words);
        bool pending = parts.Length > 1 && parts[^1].Trim(' ', ',', '.').Length == 0;
        if (pending && string.IsNullOrWhiteSpace(parts[0])) return null;
        var command = Command.Parse(pending ? parts[0].TrimEnd(' ', ',') : words);
        if (command.Kind == Operation.Stop) return command;
        if (command.Kind is Operation.Ask or Operation.FollowUp ||
            Regex.IsMatch(words, @"^(?:please )?(?:ask|follow[ -]up)\b", RegexOptions.IgnoreCase))
        {
            asking = true;
            return command.Kind is Operation.Ask or Operation.FollowUp ? command : null;
        }
        if (asking) return null;
        if (command.Kind == Operation.Type) return command;
        for (int i = 0; i < parts.Length - 1; i++)
        {
            var prior = parts[i].Trim(' ', ',', '.');
            if (prior.Length == 0) continue;
            string key = Target.Key(Command.Parse(prior).Text);
            discarded[key] = Math.Max(discarded.GetValueOrDefault(key), i + 1);
        }
        if (pending) return null;
        return discarded.GetValueOrDefault(Target.Key(command.Text)) >= parts.Length ? null : command;
    }

    public static bool RequiresReview(float confidence) => !(confidence >= 0.4f && confidence <= 1);

    public static bool RequiresReview(float confidence, IEnumerable<float> wordScores,
                                      string transcript, IEnumerable<string> alternatives)
    {
        if (RequiresReview(confidence) || wordScores.Any(RequiresReview)) return true;
        static IEnumerable<string> Numbers(string text) =>
            Regex.Matches(text, @"\d+").Select(match => match.Value);

        var numbers = Numbers(transcript).ToArray();
        return alternatives.Any(other => !numbers.SequenceEqual(Numbers(other)));
    }

    // Rejected speech can only supply an editable suggestion. Never revive
    // an earlier hypothesis, a discarded goal or a question as an action.
    public string? ReviewSuggestion(string? rejected, string lastPartial, IReadOnlyList<Target> labels)
    {
        if (string.IsNullOrWhiteSpace(rejected) || Target.Key(rejected) != Target.Key(lastPartial) ||
            Correction.IsMatch(rejected)) return null;
        var command = Receive(rejected);
        if (command?.Kind is not (Operation.Click or Operation.Find) || command.Steps != null) return null;
        var target = Target.Resolve(command.Text, labels, literal: false);
        return target != null && target.Role != "Edit" ? rejected : null;
    }

    public static void Configure(SpeechRecognitionEngine recognizer, IEnumerable<string> labels)
    {
        recognizer.EndSilenceTimeout = TimeSpan.FromMilliseconds(600);
        recognizer.EndSilenceTimeoutAmbiguous = TimeSpan.FromMilliseconds(950);
        recognizer.LoadGrammar(new DictationGrammar());
        var culture = CultureInfo.GetCultureInfo("en-US");
        var basic = new GrammarBuilder { Culture = culture };
        basic.Append(new Choices("Stop", "Cancel", "Scroll up", "Scroll down"));
        recognizer.LoadGrammar(new Grammar(basic));

        var names = labels.Where(label => !string.IsNullOrWhiteSpace(label) && label.Length <= 48 && label.All(c => char.IsAsciiLetterOrDigit(c) || c == ' '))
            .Distinct(StringComparer.OrdinalIgnoreCase).Take(80).ToArray();
        if (names.Length == 0) return;
        var action = new GrammarBuilder { Culture = culture };
        action.Append(new Choices("Click", "Open", "Find", "Press", "Choose", "Select"));
        action.Append(new Choices(names));
        var correction = new GrammarBuilder { Culture = culture };
        correction.Append(new Choices("actually", "I mean"));
        correction.Append(action);
        var phrase = new GrammarBuilder { Culture = culture };
        phrase.Append(action);
        phrase.Append(correction, 0, 1);
        recognizer.LoadGrammar(new Grammar(phrase));
    }
}
