using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.RegularExpressions;

namespace BlinkDive;

// A local proof engine for closed choices. It never knows an app/site identity
// or fixture answers. Unsupported or ambiguous wording must abstain.
internal static class LocalChoiceReasoner
{
    internal sealed record Proof(int Index, string Rule, string Explanation);
    private const string Number = @"\$?(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,4})?";
    private static readonly Regex Amount = new(Number, RegexOptions.CultureInvariant);
    private static readonly Regex Currency = new(@"\$\s*(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d{1,4})?", RegexOptions.CultureInvariant);
    private const RegexOptions O = RegexOptions.IgnoreCase | RegexOptions.CultureInvariant;
    internal static Proof? Solve(string context, string question, IReadOnlyList<string> options) =>
        Sum(context, question, options) ?? Range(context, question, options) ?? Deadline(context, question, options) ?? IssuePolicy(context, question, options);

    private static bool NumberValue(string s, out decimal value) =>
        decimal.TryParse(s.Trim().Replace("$", "").Replace(",", ""), NumberStyles.AllowDecimalPoint,
            CultureInfo.InvariantCulture, out value);
    private static string Normalize(string s) =>
        Regex.Replace(s.ToLowerInvariant(), @"[^\p{L}\p{N}]+", " ").Trim();

    private static Proof? Sum(string context, string question, IReadOnlyList<string> options)
    {
        if (!Regex.IsMatch(question, @"\b(total|sum|add up|combined amount)\b", O)) return null;
        if (Regex.IsMatch(context, @"\b(discount|subtract|refund|exclude|excluding|before tax|unpaid|remaining|difference|average|each|per item|not included|not yet included|not already included|extra fee)\b", O)) return null;
        if (Regex.IsMatch(context, @"\b(tax|shipping|fee)s?\b", O) &&
            !Regex.IsMatch(context, @"\b(?:already )?included\b", O)) return null;
        var list = Regex.Matches(context,
            @"(?i)(\$\s*\d[\d,]*(?:\.\d{1,4})?)(?:\s*(?:,\s*(?:and\s+)?|\band\s+|\+\s*)\$\s*\d[\d,]*(?:\.\d{1,4})?)+");
        var all = Currency.Matches(context);
        if (list.Count != 1) return null;
        var amounts = Currency.Matches(list[0].Value);
        if (amounts.Count != all.Count || amounts.Count < 2 || amounts.Count > 32) return null;
        decimal total = 0;
        foreach (Match match in amounts)
        {
            if (!NumberValue(match.Value, out var number) || number > 1_000_000_000m) return null;
            total += number;
        }
        var hits = options.Select((label, index) => (label, index))
            .Where(x => Regex.IsMatch(x.label.Trim(), @"^\$\s*\d[\d,]*(?:\.\d{1,4})?$") &&
                        NumberValue(x.label, out var n) && n == total).ToArray();
        if (hits.Length != 1 || options.Any(x => !Regex.IsMatch(x.Trim(), @"^\$\s*\d[\d,]*(?:\.\d{1,4})?$"))) return null;
        return new(hits[0].index, "exact-decimal-sum", $"{amounts.Count} visible currency amounts sum to {total:F2}.");
    }

    private sealed record Rule(decimal? Lower, bool IncludeLower, decimal? Upper, bool IncludeUpper, string Label)
    {
        internal bool Contains(decimal n) =>
            (Lower == null || (IncludeLower ? n >= Lower : n > Lower)) &&
            (Upper == null || (IncludeUpper ? n <= Upper : n < Upper));
    }

    private static int MatchLabel(string phrase, IReadOnlyList<string> options)
    {
        var p = Normalize(phrase);
        if (p.Length < 2) return -1;
        var exact = options.Select((v,i)=>(v:Normalize(v),i)).Where(x=>x.v==p).ToArray();
        if (exact.Length == 1) return exact[0].i;
        // Allow a rule's unique whole-word category to prefix a visible option.
        // "basic" may match "Basic service"; it cannot match both "Basic A" and "Basic B".
        var partial = options.Select((v,i)=>(v:Normalize(v),i))
            .Where(x=>x.v.StartsWith(p+" ",StringComparison.Ordinal) || p.StartsWith(x.v+" ",StringComparison.Ordinal)).ToArray();
        return partial.Length == 1 ? partial[0].i : -1;
    }

    private static Proof? Range(string context, string question, IReadOnlyList<string> options)
    {
        if (!Regex.IsMatch(question, @"\b(level|category|tier|class|range|bracket|review|band)\b", O)) return null;
        var value = Regex.Matches(context, @"\b(?:total|amount|balance|value|score|cost|price|quantity|measurement|temperature|weight)\s*(?:is|=|:)\s*(?<n>"+Number+")", O);
        if (value.Count != 1 || !NumberValue(value[0].Groups["n"].Value,out decimal n)) return null;
        string policy = context[(value[0].Index + value[0].Length)..];
        const string Consequence = @"\s+(?:are|is|require|requires|qualify for|qualifies for|mean|means|use|go to)\s+(?<label>[\p{L}\p{N}][\p{L}\p{N} -]{0,80}?)(?=[,;.]|$)";
        var rules = new List<Rule>();
        foreach (Match m in Regex.Matches(policy, @"\b(?:below|under|less than)\s+(?<b>"+Number+")"+Consequence,O))
            if (NumberValue(m.Groups["b"].Value,out var b)) rules.Add(new(null,false,b,false,m.Groups["label"].Value));
        foreach (Match m in Regex.Matches(policy, @"(?<![\d.,])(?<a>"+Number+@")\s+(?:to|through|–|-)\s*(?<b>"+Number+")"+Consequence,O))
            if (NumberValue(m.Groups["a"].Value,out var a) && NumberValue(m.Groups["b"].Value,out var b) && a<=b)
                rules.Add(new(a,true,b,true,m.Groups["label"].Value));
        foreach (Match m in Regex.Matches(policy, @"(?<![\d.,])(?<a>"+Number+@")\s+(?:or more|or higher|and above|and over)"+Consequence,O))
            if (NumberValue(m.Groups["a"].Value,out var a)) rules.Add(new(a,true,null,false,m.Groups["label"].Value));
        foreach (Match m in Regex.Matches(policy, @"\b(?:above|over|greater than)\s+(?<a>"+Number+")"+Consequence,O))
            if (NumberValue(m.Groups["a"].Value,out var a)) rules.Add(new(a,false,null,false,m.Groups["label"].Value));
        if (rules.Count != options.Count || rules.Count < 2) return null;
        // No unparsed numeric constraints are allowed: one or two numbers per rule.
        int expected = rules.Sum(r=>(r.Lower.HasValue?1:0)+(r.Upper.HasValue?1:0));
        if (Amount.Matches(policy).Count != expected) return null;
        int[] keys = rules.Select(r=>MatchLabel(r.Label,options)).ToArray();
        if (keys.Any(i=>i<0) || keys.Distinct().Count()!=rules.Count) return null;
        var selected = rules.Select((r,i)=>(r,i)).Where(x=>x.r.Contains(n)).ToArray();
        if (selected.Length != 1) return null;
        // Reject contradictory overlaps anywhere, not just at this value.
        for(int i=0;i<rules.Count;i++)
            for(int j=i+1;j<rules.Count;j++)
            {
                var a=rules[i]; var b=rules[j];
                bool disjoint=(a.Upper.HasValue&&b.Lower.HasValue&&(a.Upper<b.Lower||a.Upper==b.Lower&&!(a.IncludeUpper&&b.IncludeLower)))||
                              (b.Upper.HasValue&&a.Lower.HasValue&&(b.Upper<a.Lower||b.Upper==a.Lower&&!(b.IncludeUpper&&a.IncludeLower)));
                if(!disjoint)return null;
            }
        return new(keys[selected[0].i],"explicit-numeric-interval",$"The visible value {n} matches exactly one stated numeric rule.");
    }


    // Interpret a closed, explicitly displayed policy of issue -> outcome.
    // Outcomes are derived from the visible rules, never embedded in the engine.
    // Facts are three-valued; unrecognized evidence remains unknown.
    private enum Truth { Unknown, False, True }
    private static Truth Merge(bool positive,bool negative) =>
        positive==negative ? Truth.Unknown : positive ? Truth.True : Truth.False;
    private static string? IssueKind(string condition) =>
        Regex.IsMatch(condition,@"\b(?:missing|absent|omitted)\b",O) ? "absence" :
        Regex.IsMatch(condition,@"\b(?:mismatch|does not match|do not match|disagree|inconsistent)\b",O) ? "mismatch" :
        Regex.IsMatch(condition,@"\b(?:discrepanc(?:y|ies)|issues?|errors?|problems?)\b",O) ? "any-issue" : null;
    private static bool Negated(string condition) =>
        Regex.IsMatch(condition,@"^\s*(?:no|zero|without|not any|none of the)\b",O);

    private static Truth IssueFact(string kind,string facts)
    {
        if(kind=="absence")
        {
            bool no=Regex.IsMatch(facts,@"\b(?:no|zero)\s+(?:missing|absent|omitted)\s+[\p{L}]+\b|\b(?:none|not any)\s+(?:of\s+the\s+)?[\p{L}]+\s+(?:are|is)\s+(?:missing|absent|omitted)\b|\ball\s+(?:required\s+)?[\p{L}]+\s+are\s+present\b",O);
            bool yes=Regex.IsMatch(facts,@"\b(?:one|two|three|four|five|a|an|some|[1-9]\d*)\s+(?:[\p{L}]+\s+){1,3}(?:is|are|was|were)\s+(?:missing|absent|omitted)\b|\b(?:one|two|three|four|five|some|[1-9]\d*)\s+(?:missing|absent|omitted)\s+[\p{L}]+\b",O);
            return Merge(yes,no);
        }
        if(kind=="mismatch")
        {
            bool no=Regex.IsMatch(facts,@"\b(?:all|every|each)\s+(?:(?:other|listed|recorded|required|reported|expected|entered)\s+)?(?:prices?|amounts?|values?|records?|entries|fields?|totals?|counts?)\s+(?:match|matches|agree|agrees|are identical|is identical)\b|\b(?:no|zero)\s+(?:price |amount |value |record )?(?:mismatch(?:es)?|inconsistenc(?:y|ies))\b",O);
            bool yes=Regex.IsMatch(facts,@"\b(?:one|two|a|an|some|[1-9]\d*)\s+(?:price|amount|value|record|entry|field|total|count)s?\s+(?:does not match|do not match|is mismatched|are mismatched|disagrees?|is inconsistent|are inconsistent)\b|\b(?:a|one|some|[1-9]\d*)\s+(?:price |amount |value |record )?mismatch(?:es)?\b",O);
            return Merge(yes,no);
        }
        if(kind=="any-issue")
        {
            bool no=Regex.IsMatch(facts,@"\b(?:no|zero)\s+(?:discrepanc(?:y|ies)|issues?|errors?|problems?)\b",O);
            bool yes=Regex.IsMatch(facts,@"\b(?:one|two|some|a|an|[1-9]\d*)\s+(?:discrepanc(?:y|ies)|issues?|errors?|problems?)\b",O);
            return Merge(yes,no);
        }
        return Truth.Unknown;
    }

    private static Proof? IssuePolicy(string context,string question,IReadOnlyList<string> options)
    {
        if(!Regex.IsMatch(question,@"\b(?:result|outcome|status|decision|classification|category|resolution)\b",O))return null;
        var policy=Regex.Match(context,@"\bpolicy\s*:\s*",O);
        if(!policy.Success)return null;
        string facts=context[..policy.Index].Trim();
        string rulesText=context[(policy.Index+policy.Length)..].Trim().TrimEnd('.');
        var rules=rulesText.Split(';',StringSplitOptions.TrimEntries|StringSplitOptions.RemoveEmptyEntries);
        if(rules.Length!=options.Count||rules.Length<2)return null;
        var mapping=new List<(string kind,bool negated,int index)>();
        foreach(string r in rules)
        {
            var match=Regex.Match(r,@"^(?<condition>.+?)\s+(?:means|mean|implies|indicates|requires|require)\s+(?<outcome>.+)$",O);
            if(!match.Success)return null;
            string condition=match.Groups["condition"].Value;
            string? kind=IssueKind(condition);
            int idx=MatchLabel(match.Groups["outcome"].Value,options);
            if(kind==null||idx<0||mapping.Any(m=>m.kind==kind||m.index==idx))return null;
            mapping.Add((kind,Negated(condition),idx));
        }
        var truths=mapping.ToDictionary(m=>m.kind,m=>IssueFact(m.kind,facts));
        if(truths.ContainsKey("any-issue"))
        {
            var others=truths.Where(x=>x.Key!="any-issue").Select(x=>x.Value).ToArray();
            var derived=others.Any(t=>t==Truth.True)?Truth.True :
                (others.Length>0&&others.All(t=>t==Truth.False)?Truth.False:Truth.Unknown);
            if(truths["any-issue"]!=Truth.Unknown&&derived!=Truth.Unknown&&truths["any-issue"]!=derived)return null;
            if(truths["any-issue"]==Truth.Unknown)truths["any-issue"]=derived;
        }
        var selected=mapping.Where(m=>m.negated?truths[m.kind]==Truth.False:truths[m.kind]==Truth.True).ToArray();
        if(selected.Length!=1)return null;
        // Closed policy: all alternative conditions must be explicitly false.
        // If a problem is established, the no-problem clause is refuted; any
        // potentially competing unknown positive issue prevents automatic choice.
        if(mapping.Any(m=>m.index!=selected[0].index &&
            (truths[m.kind]==Truth.Unknown)))return null;
        return new(selected[0].index,"visible-issue-policy","Exactly one displayed policy condition is established by the visible facts.");
    }

    private static readonly string[] Days=["Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday"];
    private const string Day = @"(?:(?<next>next)\s+)?(?<day>Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)(?:\s+(?<period>morning|afternoon|evening|night))?";
    private static (int day, int? time) Date(Match m)
    {
        int d=Array.FindIndex(Days,v=>v.Equals(m.Groups["day"].Value,StringComparison.OrdinalIgnoreCase));
        if(m.Groups["next"].Success)d+=7;
        int? t=m.Groups["period"].Value.ToLowerInvariant() switch { "morning"=>0,"afternoon"=>1,"evening"=>2,"night"=>3,_=>null };
        return(d,t);
    }

    private static Proof? Deadline(string context, string question, IReadOnlyList<string> options)
    {
        if (!Regex.IsMatch(question, @"\b(deadline|arrival|arrive|delivery|schedule|date|time|meets)\b", O)) return null;
        var due=Regex.Matches(context,@"\b(?:needed|due|required|deadline(?: is)?|must arrive)(?:\s+by|\s+on)?\s+"+Day,O);
        if(due.Count!=1)return null;
        var limit=Date(due[0]);
        var result = new List<int>();
        // All choices must have exactly one literal schedule. Use complete labels and
        // their unique first-word aliases (e.g. Express -> Express delivery).
        for(int i=0;i<options.Count;i++)
        {
            var words=Normalize(options[i]).Split(' ',StringSplitOptions.RemoveEmptyEntries);
            if(words.Length==0)return null;
            string alias=Regex.Escape(words[0]);
            if(options.Where((_,j)=>j!=i).Any(x=>Normalize(x).Split(' ')[0]==words[0]))return null;
            var arrival=Regex.Matches(context,@"\b"+alias+@"(?:\s+(?:delivery|shipping|service|option))?\s+arrives?\s+"+Day,O);
            if(arrival.Count!=1)return null;
            var d=Date(arrival[0]);
            if(d.day<limit.day || (d.day==limit.day && d.time.HasValue && limit.time.HasValue && d.time<=limit.time))
                result.Add(i);
            else if(d.day==limit.day && (!d.time.HasValue||!limit.time.HasValue))return null;
        }
        return result.Count==1 ? new(result[0],"unique-deadline-compatible-option","Exactly one visible schedule meets the stated deadline.") : null;
    }
}
