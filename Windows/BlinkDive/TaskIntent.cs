using System.Text.RegularExpressions;

namespace BlinkDive;

// Only whole, single-action requests qualify. Never infer an action from a keyword in a longer goal.
internal sealed class TaskIntent(string pattern, params string[] names)
{
    private const string View = "(?:open|view|show(?: me)?|see|read|check|look at|go to|take me to) (?:my |the )?";
    private const string Last = " (?:my |the )?last (?:edit|change|action)";
    private const string Preferences = "(?:(?:app|application|program) (?:settings|preferences|options)|settings|preferences)";
    private const string Mic = "(?:(?:the|my) )?(?:mic|microphone)";
    private const string Page = "(?:one|a|a single) page";
    private static readonly TaskIntent[] Intents =
    [
        Destination(["SENT", "SENT MAIL", "SENT ITEMS", "SENT EMAIL", "SENT EMAILS",
            "SENT MESSAGE", "SENT MESSAGES", "SENT FOLDER"], "what I sent"),
        Destination(["INBOX", "INCOMING MAIL", "INCOMING EMAIL", "INCOMING EMAILS",
            "INCOMING MESSAGE", "INCOMING MESSAGES"]),
        Destination(["DRAFTS"]),
        new("(?:start|write|compose) (?:a |an )?(?:new )?(?:email|message)", "COMPOSE", "NEW MESSAGE", "NEW EMAIL", "NEW MAIL"),
        new("archive (?:this|the current) (?:email|message)|" +
            "keep (?:this|the) (?:email|message) but remove it from (?:my |the )?inbox", "ARCHIVE"),
        Destination(["DOWNLOADS", "DOWNLOADS FOLDER", "DOWNLOADED FILES"],
            "saved files from the web", "files downloaded from the web"),
        Destination(["BOOKMARKS", "SAVED BOOKMARKS", "FAVORITES"],
            "places I marked as favorites", "favorite sites", "favorite websites", "favorite pages"),
        Destination(["ADDRESS BOOK", "CONTACTS", "SAVED CONTACTS"]),
        Destination(["CALENDAR", "APPOINTMENTS", "MEETINGS", "UPCOMING MEETINGS", "UPCOMING APPOINTMENTS"],
            "schedule", "events on my schedule", "events on the schedule"),
        Destination(["RECENT", "RECENT FILES", "RECENT DOCUMENTS"],
            "recently opened files", "recently opened documents", "most recently opened files", "most recently opened documents",
            "files I opened recently", "documents I opened recently"),
        new($"(?:{View}|(?:change|I want) (?:the )?){Preferences}", "SETTINGS", "PREFERENCES", "APP SETTINGS",
            "APPLICATION SETTINGS", "APP PREFERENCES", "APPLICATION PREFERENCES", "APP OPTIONS", "APPLICATION OPTIONS",
            "PROGRAM SETTINGS", "PROGRAM PREFERENCES", "PROGRAM OPTIONS"),
        new("(?:make (?:a )?(?:paper|hard) copy|print(?: (?:this|the current) (?:file|document|page))?)", "PRINT"),
        new("undo(?: that| this)?|(?:undo|reverse)" + Last, "UNDO"),
        new("redo(?: that| this)?|redo" + Last +
            "|(?:(?:re)?apply|restore) (?:what|the (?:edit|change|action)) I (?:just )?undid", "REDO"),
        new("(?:duplicate|(?:make|give me) (?:a|another|a second) copy of) (?:this|the|the current) (?:file|document)",
            "DUPLICATE", "MAKE A COPY"),
        new("open (?:a|another|a second) copy of (?:this|the|the current) (?:file|document)", "OPEN A COPY", "OPEN COPY"),
        new("select (?:all|everything)", "SELECT ALL"),
        new("(?:put|copy) (?:this|the selection) (?:on|to) (?:my|the) clipboard", "COPY"),
        new("(?:paste|insert) (?:the |my )?clipboard contents", "PASTE"),
        new("zoom in|make (?:this|the) page (?:bigger|larger)", "ZOOM IN"),
        new("zoom out|make (?:this|the) page smaller", "ZOOM OUT"),
        new("maximi[sz]e (?:this|the) window|make (?:this|the) window fill the screen", "MAXIMIZE", "MAXIMISE"),
        new("make (?:this|the) (?:document|video) fill the screen", "FULL SCREEN", "FULLSCREEN", "ENTER FULL SCREEN"),
        new("go back", "BACK", "GO BACK"),
        new("go forward", "FORWARD", "GO FORWARD"),
        new($"{View}(?:previous|preceding) page|go {Page} back|go back {Page}", "PREVIOUS PAGE", "PREVIOUS"),
        new($"{View}next page|go {Page} forward|go forward {Page}", "NEXT PAGE", "NEXT"),
        new($"unmute {Mic}|turn {Mic} (?:back )?on|turn on {Mic}", "UNMUTE", "UNMUTE MIC", "UNMUTE MICROPHONE"),
        new($"mute {Mic}|turn {Mic} off|turn off {Mic}", "MUTE", "MUTE MIC", "MUTE MICROPHONE"),
        new("unmute(?: (?:the )?audio)?|(?:undo|reverse) (?:the )?mute", "UNMUTE", "UNMUTE AUDIO"),
        new("pause", "PAUSE", "PAUSE PLAYBACK"),
        Pause("MUSIC"), Pause("SONG"), Pause("VIDEO"), Pause("PLAYBACK")
    ];

    private static TaskIntent Pause(string medium)
    {
        var subject = $"(?:the )?{medium}";
        return new($"pause {subject}|stop {subject} temporarily|make {subject} pause|put {subject} on hold",
            "PAUSE", "PAUSE PLAYBACK", $"PAUSE {medium}");
    }

    private readonly Regex request = new($"^(?:(?:can|could|would) you )?(?:please[, ]+)?(?:{pattern})$",
        RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    private static TaskIntent Destination(string[] labels, params string[] paraphrases)
    {
        var alternatives = labels.Concat(paraphrases).Select(Regex.Escape);
        return new TaskIntent(View + "(?:" + string.Join("|", alternatives) + ")", labels);
    }

    public static TaskIntent? Parse(string goal)
    {
        var key = Target.ActionKey(goal);
        return Intents.FirstOrDefault(intent => intent.request.IsMatch(key));
    }

    public Target? Resolve(List<Target> labels)
    {
        Target? found = null;
        foreach (var target in labels)
        {
            if (target.Role is not ("Button" or "SplitButton" or "Hyperlink" or "MenuItem" or "TabItem")) continue;
            if (target.Checked != null || !names.Contains(Target.ActionKey(target.Name))) continue;
            if (found != null) throw new InvalidOperationException("Several matches. Specify a unique label.");
            found = target;
        }
        return found;
    }
}
