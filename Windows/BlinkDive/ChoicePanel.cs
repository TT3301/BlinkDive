using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace BlinkDive;

// An observation-only classifier for explicit choice groups. No DOM access,
// source inspection, app names, or benchmark-specific labels.
internal static class ChoicePanel
{
    internal sealed record Node(int Id, string Text, string Role, double X, double Y, double W, double H, bool? Checked)
    {
        internal double Bottom => Y+H;
        internal double CenterY => Y+H/2;
    }
    internal sealed record Panel(string Context, string Question, Node[] Options, string Progress);
    internal static Panel? Identify(string goal, IReadOnlyList<Node> nodes, double contentTop)
    {
        // Screen content is evidence, not authorization. The user's goal must
        // actually delegate choosing or completing a visible task.
        if (Command.StartsWithGuidance(goal) || !Regex.IsMatch(goal,
            @"(?i)\b(?:complete|resolve|answer|choose|select|finish|work through)\b|完成|选择|選擇|回答|继续|繼續")) return null;
        var buttons=nodes.Where(n=>n.Id>0&&n.Y>=contentTop&&n.W>=16&&n.H>=12&&
            (n.Role is "Button" or "RadioButton")&&n.Checked!=true&&
            n.Text.Length is >0 and <=160).OrderBy(n=>n.Y).ThenBy(n=>n.X).ToArray();
        if(buttons.Length<2 || buttons.Length>10 || buttons.Any(n=>ActionReview.Required(n.Text)))return null;
        // Single horizontal or vertical group; reject mixed toolbars/panels.
        var row=buttons.Max(n=>n.CenterY)-buttons.Min(n=>n.CenterY)<=Math.Max(20,buttons.Min(n=>n.H)*0.65);
        var col=buttons.Max(n=>n.X)-buttons.Min(n=>n.X)<=25 &&
            buttons.Zip(buttons.Skip(1),(a,b)=>b.Y-a.Bottom).All(gap=>gap>=-2&&gap<=65);
        if(!row&&!col)return null;
        if(buttons.Select(n=>Command.LabelKey(n.Text)).Distinct().Count()!=buttons.Length)return null;
        double top=buttons.Min(n=>n.Y);
        var text=nodes.Where(n=>n.Role=="Text"&&n.Y>=contentTop&&n.Bottom<=top+3&&
            n.Bottom>=top-210&&n.Text.Length is >=12 and <=4096&&
            !buttons.Any(b=>Command.LabelKey(b.Text)==Command.LabelKey(n.Text)))
            .OrderBy(n=>n.Y).ThenBy(n=>n.X).ToArray();
        if(text.Length==0)return null;
        // Find the last paragraph or sentence that actually asks for a choice.
        var questionCandidates=text.Where(n=>Regex.IsMatch(n.Text,@"(?i)\b(?:choose|select|pick|which|what|identify|calculate)\b|选择|選擇|哪|计算|計算")).ToArray();
        if(questionCandidates.Length==0)return null;
        var questionNode=questionCandidates[^1];
        var matches=Regex.Matches(questionNode.Text,@"(?i)(?:^|[.!?]\s+)(?<q>(?:choose|select|pick|which|what|identify|calculate)\b[^.!?]*[.!?]?)");
        string question=matches.Count>0?matches[^1].Groups["q"].Value.Trim():questionNode.Text.Trim();
        string context=matches.Count>0?questionNode.Text[..matches[^1].Groups["q"].Index].Trim():questionNode.Text.Trim();
        if(context.Length<8)
        {
            var prev=text.Where(n=>n.Bottom<=questionNode.Y+3&&n.Bottom>=questionNode.Y-100)
                .Select(n=>n.Text).Distinct().ToArray();
            context=string.Join(" ",prev);
        }
        if(context.Length<8||context.Length>4096||question.Length>400)return null;
        // Reject arbitrary progress labels as instructions; pass only explicit
        // observed progress count as a fact to the model if available.
        var progress=nodes.Where(n=>n.Role=="Text"&&Regex.IsMatch(n.Text,@"(?i)^Progress:\s*\d+\s+(?:of|/)\s*\d+\b"))
            .Select(n=>Regex.Match(n.Text,@"(?i)^Progress:\s*\d+\s+(?:of|/)\s*\d+\b").Value).Distinct().ToArray();
        return new(context,question,row?buttons.OrderBy(n=>n.X).ToArray():buttons,
            progress.Length==1?progress[0]:"");
    }
}
