using System.Text.RegularExpressions;

namespace BlinkDive;

// Only whole, single-action requests qualify. Never infer an action from a keyword in a longer goal.
internal sealed class TaskIntent(string pattern, params string[] names)
{
    private const string View = "(?:open|view|show(?: me)?|see|read|check|look at|go to|take me to) (?:my |the )?";
    private const string Last = " (?:my |the )?last (?:edit|change|action)";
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
        Destination(["BOOKMARKS", "SAVED BOOKMARKS"]),
        new("(?:make (?:a )?(?:paper|hard) copy|print(?: (?:this|the current) (?:file|document|page))?)", "PRINT"),
        new("undo(?: that| this)?|(?:undo|reverse)" + Last, "UNDO"),
        new("redo(?: that| this)?|redo" + Last, "REDO"),
        new("(?:put|copy) (?:this|the selection) (?:on|to) (?:my|the) clipboard", "COPY"),
        new("(?:paste|insert) (?:the |my )?clipboard contents", "PASTE"),
        new("zoom in|make (?:this|the) page (?:bigger|larger)", "ZOOM IN"),
        new("zoom out|make (?:this|the) page smaller", "ZOOM OUT"),
        new("go back", "BACK"),
        new("go forward", "FORWARD")
    ];

    private readonly Regex request = new($"^(?:please[, ]+)?(?:{pattern})$",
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
