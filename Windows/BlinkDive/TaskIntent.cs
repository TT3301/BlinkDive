using System.Text.RegularExpressions;

namespace BlinkDive;

// Only whole, single-action requests qualify. Never infer an action from a keyword in a longer goal.
internal sealed class TaskIntent(string pattern, params string[] names)
{
    private const string View = "(?:open|view|show(?: me)?|see|read|check|look at|go to|take me to) (?:my |the )?";
    private const string Last = " (?:my |the )?last (?:edit|change|action)";
    private static readonly TaskIntent[] Intents =
    [
        new(View + "(?:sent(?: mail| emails?| messages?| items| folder)?|what I sent)",
            "SENT", "SENT MAIL", "SENT ITEMS", "SENT MESSAGES"),
        new(View + "(?:inbox|incoming (?:mail|emails?|messages?))", "INBOX"),
        new(View + "drafts", "DRAFTS"),
        new("(?:start|write|compose) (?:a |an )?(?:new )?(?:email|message)", "COMPOSE", "NEW MESSAGE", "NEW EMAIL", "NEW MAIL"),
        new("archive (?:this|the current) (?:email|message)|" +
            "keep (?:this|the) (?:email|message) but remove it from (?:my |the )?inbox", "ARCHIVE"),
        new(View + "(?:downloads(?: folder)?|downloaded files|saved files from the web|files downloaded from the web)",
            "DOWNLOADS"),
        new(View + "(?:saved )?bookmarks", "BOOKMARKS"),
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

    public static TaskIntent? Parse(string goal)
    {
        var key = Target.Key(goal);
        return Intents.FirstOrDefault(intent => intent.request.IsMatch(key));
    }

    public Target? Resolve(List<Target> labels)
    {
        Target? found = null;
        foreach (var target in labels)
        {
            if (target.Role is not ("Button" or "SplitButton" or "Hyperlink" or "MenuItem" or "TabItem")) continue;
            if (target.Checked != null || !names.Contains(Target.Key(target.Name).TrimEnd('…').TrimEnd())) continue;
            if (found != null) throw new InvalidOperationException("Several matches. Specify a unique label.");
            found = target;
        }
        return found;
    }
}
