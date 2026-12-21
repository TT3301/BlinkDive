using Windows.Globalization;
using Windows.Media.SpeechRecognition;

namespace BlinkDive;

internal sealed record WinRtSpeechResult(bool Succeeded, string Text, bool PrivacyBlocked = false, string? Error = null);

/// <summary>
/// Modern Windows 10/11 WinRT neural dictation wrapper (same engine family as Win+H Voice Typing),
/// supporting both English (en-US) and Chinese (zh-Hans-CN / zh-Hant) installed topic packs.
/// Automatically falls back when Windows Online Speech Privacy is disabled.
/// </summary>
internal sealed class WinRtSpeech : IDisposable
{
    private SpeechRecognizer? recognizer;
    private int disposed;

    internal static string[] GetInstalledLanguages()
    {
        try
        {
            return SpeechRecognizer.SupportedTopicLanguages
                .Select(l => l.LanguageTag)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToArray();
        }
        catch (Exception)
        {
            return [];
        }
    }

    internal static Language? ResolveLanguage(int preferenceIndex)
    {
        // 0 = Auto (System UI/Speech language), 1 = English (US), 2 = Chinese (zh-Hans-CN / zh-Hant)
        try
        {
            var supported = SpeechRecognizer.SupportedTopicLanguages;
            if (supported.Count == 0) return null;

            Language? Match(params string[] prefixes)
            {
                foreach (string prefix in prefixes)
                {
                    var exact = supported.FirstOrDefault(l => l.LanguageTag.Equals(prefix, StringComparison.OrdinalIgnoreCase));
                    if (exact != null) return exact;
                    var starts = supported.FirstOrDefault(l => l.LanguageTag.StartsWith(prefix, StringComparison.OrdinalIgnoreCase));
                    if (starts != null) return starts;
                }
                return null;
            }

            if (preferenceIndex == 1) return Match("en-US", "en-GB", "en");
            if (preferenceIndex == 2) return Match("zh-Hant", "zh-TW", "zh-Hans-CN", "zh-CN", "zh");

            // Auto: prefer current UI language if supported, else system speech language
            string uiTag = System.Globalization.CultureInfo.CurrentUICulture.Name;
            if (uiTag.StartsWith("zh", StringComparison.OrdinalIgnoreCase))
                return Match(uiTag, "zh-Hant", "zh-Hans-CN", "zh") ?? SpeechRecognizer.SystemSpeechLanguage;
            return Match(uiTag) ?? SpeechRecognizer.SystemSpeechLanguage;
        }
        catch (Exception)
        {
            return null;
        }
    }

    public async Task<WinRtSpeechResult> RecognizeOnceAsync(
        int languagePreference,
        Action<string> onHypothesis,
        CancellationToken token)
    {
        try
        {
            var language = ResolveLanguage(languagePreference);
            recognizer = language != null ? new SpeechRecognizer(language) : new SpeechRecognizer();
            recognizer.Constraints.Add(new SpeechRecognitionTopicConstraint(SpeechRecognitionScenario.Dictation, "dictation"));
            recognizer.Timeouts.InitialSilenceTimeout = TimeSpan.FromSeconds(7);
            recognizer.Timeouts.EndSilenceTimeout = TimeSpan.FromMilliseconds(900);
            recognizer.Timeouts.BabbleTimeout = TimeSpan.FromSeconds(18);
            try { recognizer.UIOptions.ShowConfirmation = false; } catch (Exception) { }

            var compiled = await recognizer.CompileConstraintsAsync().AsTask(token);
            if (compiled.Status != SpeechRecognitionResultStatus.Success)
                return new WinRtSpeechResult(false, "", Error: $"Speech grammar compile status: {compiled.Status}");

            string lastHypothesis = "";
            recognizer.HypothesisGenerated += (_, args) =>
            {
                string text = args.Hypothesis?.Text?.Trim() ?? "";
                if (text.Length > 0)
                {
                    lastHypothesis = text;
                    onHypothesis(text);
                }
            };

            var op = recognizer.RecognizeAsync();
            using var reg = token.Register(() =>
            {
                try { op.Cancel(); } catch (Exception) { }
            });
            var result = await op.AsTask(token);
            if (result.Status == SpeechRecognitionResultStatus.Success && !string.IsNullOrWhiteSpace(result.Text))
                return new WinRtSpeechResult(true, result.Text.Trim());

            if (!string.IsNullOrWhiteSpace(lastHypothesis))
                return new WinRtSpeechResult(true, lastHypothesis);

            return new WinRtSpeechResult(false, "", Error: $"Status: {result.Status}");
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception err)
        {
            // 0x80045509 = SPERR_SPEECH_PRIVACY_POLICY_NOT_ACCEPTED (Windows Online Speech toggle is off)
            bool privacy = unchecked((uint)err.HResult) == 0x80045509 ||
                           err.Message.Contains("privacy", StringComparison.OrdinalIgnoreCase);
            return new WinRtSpeechResult(false, "", PrivacyBlocked: privacy, Error: err.Message);
        }
        finally
        {
            Dispose();
        }
    }

    public void Stop()
    {
        try { recognizer?.StopRecognitionAsync(); }
        catch (Exception) { }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref disposed, 1) != 0) return;
        try { recognizer?.Dispose(); } catch (Exception) { }
        recognizer = null;
    }
}
