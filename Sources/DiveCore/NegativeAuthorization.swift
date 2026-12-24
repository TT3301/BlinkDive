import Foundation

/// Independent check for explicit user prohibitions. This is not a
/// target ranker: it only rejects a proposed operation that contradicts
/// a named negative instruction in the user's own request.
public enum NegativeAuthorization {
    private struct Rule {let verb:String;let target:String}
    private static func words(_ value:String)->[String] {
        value.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .split{ !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    private static func contains(_ value:String,_ phrase:String)->Bool {
        let a=words(value),b=words(phrase)
        guard !b.isEmpty,b.count<=a.count else{return false}
        return (0...(a.count-b.count)).contains{Array(a[$0..<($0+b.count)])==b}
    }
    private static func rules(_ goal:String)->[Rule] {
        var result=[Rule]()
        for raw in UserClauseTokenizer.split(goal) {
            let clause=raw.replacingOccurrences(of:#"(?i)^(?:and then|then|and|but|please)\s+"#,with:"",options:.regularExpression)
            if let p=clause.range(of:#"(?i)^leave\s+"#,options:.regularExpression),
               let suffix=clause.range(of:#"(?i)\s+unchanged[.!?]?$"#,options:.regularExpression),p.upperBound<suffix.lowerBound {
                let name=String(clause[p.upperBound..<suffix.lowerBound]).replacingOccurrences(of:#"(?i)^the\s+"#,with:"",options:.regularExpression)
                result.append(.init(verb:"mutate",target:name));continue
            }
            guard let p=clause.range(of:#"(?i)^(?:do not|don't|never|avoid)\s+"#,options:.regularExpression) else{continue}
            let rest=String(clause[p.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
            let terms=rest.split(maxSplits:1,whereSeparator:{$0.isWhitespace})
            guard let first=terms.first else{continue}
            let verb=String(first).lowercased()
            let target=terms.count>1 ? String(terms[1]).replacingOccurrences(of:#"(?i)^(?:the|any)\s+"#,with:"",options:.regularExpression) : ""
            result.append(.init(verb:verb,target:target))
        }
        return result
    }
    /// Explicit opposite direction is never a legal alternative for a
    /// single-polarity command. Do not infer this across a compound plan.
    public static func contradictsPolarity(control:Planner.DesktopControlSummary,goal:String)->Bool {
        let clauses=UserClauseTokenizer.split(goal)
        guard clauses.count==1,let goal=clauses.first else{return false}
        let requested=words(goal),actual=words(control.text)
        guard let lead=requested.first,let visible=actual.first else{return false}
        let pairs:[(Set<String>,Set<String>)]=[
            (["increase","raise"],["decrease","lower"]),
            (["enable","activate"],["disable","deactivate"]),
            (["accept","agree"],["decline","reject"]),
            (["undo"],["redo"]),(["next"],["previous"]),(["expand"],["collapse"])
        ]
        for (a,b) in pairs where (a.contains(lead) && b.contains(visible)) || (b.contains(lead) && a.contains(visible)) {return true}
        return false
    }
    public static func protectedUnchangedNames(_ goal:String)->[String] {
        rules(goal).filter{$0.verb=="mutate"}.map(\.target)
    }
    public static func hasExplicitProhibition(_ goal:String)->Bool {!rules(goal).isEmpty}
    public static func denies(action:String,control:Planner.DesktopControlSummary?,context:Planner.DesktopAgentContext,keys:String?=nil,submit:Bool=false,value:String?=nil)->Bool {
        guard ["click","click_point","fill","select_option","type","shortcut","launch_app","open_url","focus_window"].contains(action) else{return false}
        if action=="click",let control,contradictsPolarity(control:control,goal:context.goal) {return true}
        for r in rules(context.goal) {
            let any=["","any","anything","everything","it","them","this","that"].contains(normalize(r.target))
            if ["interact","act"].contains(r.verb) && any {return true}
            if r.verb=="click" && any && ["click","click_point"].contains(action) {return true}
            if any && ["type","fill","change","set","mutate"].contains(r.verb) && ["type","fill","select_option"].contains(action) {return true}
            if r.verb=="save",action=="shortcut",let keys,["cmd+s","command+s","cmds","commands","⌘s"].contains(normalize(keys)) {return true}
            if ["submit","save","apply","publish","send"].contains(r.verb),submit && ["fill","type"].contains(action) {return true}
            if action=="select_option",["select","choose","pick"].contains(r.verb),let value,contains(value,r.target) {return true}
            // If a point has no independently identified control, it cannot
            // establish that it avoids the explicitly prohibited operation.
            if action=="click_point" && control==nil {return true}
            guard let c=control else{continue}
            let near=c.nearby ?? context.controls.filter { other in
                guard other.role=="AXStaticText",let a=c.y,let b=other.y else{return false}
                return abs(a-b)<=34
            }.map(\.text)
            let targetMatches=contains(c.text,r.target) || near.contains{contains($0,r.target)}
            if ["click","mutate","change","set","fill","type","select","check","uncheck","enable","disable"].contains(r.verb) {
                if any || targetMatches {return true}
                continue
            }
            let matchesVerb=words(c.text).first==r.verb
            if matchesVerb && any {return true}
            if matchesVerb && targetMatches {return true}
            // A generic prohibited action in a repeated row without row
            // evidence cannot establish the forbidden entity is excluded.
            if matchesVerb && !any && near.isEmpty &&
               !words(c.text).dropFirst().contains(where:{!$0.isEmpty}) &&
               context.controls.filter({normalize($0.text)==normalize(c.text)}).count>1 {return true}
        }
        return false
    }
}
