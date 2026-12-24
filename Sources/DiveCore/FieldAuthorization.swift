import Foundation

/// Independent authority for model-selected writes. It does not plan a
/// task or invent a value; it rejects cross-field and incorrect literal
/// assignments stated explicitly by the user.
public enum FieldAuthorization {
    public struct Assignment:Equatable,Sendable {
        public let label:String
        public let value:String
        public let requiredWindow:String?
        public let requiresReference:Bool
        public let clauseIndex:Int
    }
    /// A reference is bound only to a user-named window that is uniquely
    /// present and currently active. A model-selected title is never proof.
    private static func windowMatches(_ title:String, windows:[Planner.DesktopWindowSummary])->Bool {
        let key=normalize(title)
        guard !key.isEmpty else{return false}
        let candidates=windows.filter { w in
            let observed=normalize(w.title)
            return observed==key || observed==normalize(title+" window")
        }
        return candidates.count==1 && candidates[0].isFrontmost && candidates[0].windowId != nil
    }
    /// Canonical wording for explicit, named field assignments. A caller
    /// still needs an exact live editable/popup role; this does not infer a
    /// field or option from the benchmark, page text or model.
    public static func canonicalAssignmentClause(_ clause:String)->String {
        let raw=clause.trimmingCharacters(in:.whitespacesAndNewlines)
        let outside=raw.replacingOccurrences(of:#"\"[^\"]*\"|“[^”]*”"#,with:"<literal>",options:.regularExpression)
        guard outside.range(of:#"(?i)\b(?:and|then|but|if|unless|except|never|not|without|actually|instead|before|after)\b"#,options:.regularExpression)==nil else{return raw}
        func captures(_ pattern:String)->[String]? {
            guard let regex=try? NSRegularExpression(pattern:pattern),
                  let m=regex.firstMatch(in:raw,range:NSRange(raw.startIndex...,in:raw)),m.numberOfRanges==3,
                  let a=Range(m.range(at:1),in:raw),let b=Range(m.range(at:2),in:raw) else{return nil}
            return [String(raw[a]),String(raw[b])]
        }
        let field=#"([\p{L}\p{N}][\p{L}\p{N} _'-]{0,79}?)"#
        if let pair=captures("(?i)^replace\\s+(?:the\\s+)?"+field+"\\s+with\\s+(.+)$") {
            return "set "+pair[0]+" to "+pair[1]
        }
        if let pair=captures("(?i)^select\\s+(.+?)\\s+as\\s+(?:the\\s+)?"+field+"[.!?]?$") {
            return "set "+pair[1]+" to "+pair[0]
        }
        return raw
    }

    private static func recognized(_ goal:String)->[Assignment] {
        let raw=Intent.requestText(goal)
        guard raw.count<=2000 else{return []}
        let parts=UserClauseTokenizer.split(raw)
        var answer=[Assignment]()
        var requiredWindow:String?
        for (index,rawPart) in parts.enumerated() {
            let original=rawPart.replacingOccurrences(of:#"(?i)^(?:and then|then|and)\s+"#,with:"",options:.regularExpression)
            let part=canonicalAssignmentClause(original)
            let masked=part.replacingOccurrences(of:#"\"[^\"]*\"|“[^”]*”"#,with:"<literal>",options:.regularExpression)
            // Scope changes only on an explicit, literal window directive.
            // Other navigations clear it; no entity reference is inferred.
            if let focus=part.range(of:#"(?i)^(?:switch to|focus(?: on)?|activate|bring up)\s+(?:the\s+)?"#,options:.regularExpression) {
                let remainder=String(part[focus.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines)
                if let suffix=remainder.range(of:#"(?i)\s+window[.!?]?$"#,options:.regularExpression),
                   remainder.range(of:#"(?i)\b(?:and|then|but|if|unless|instead|not)\b"#,options:.regularExpression)==nil {
                    let title=String(remainder[..<suffix.lowerBound]).trimmingCharacters(in:.whitespacesAndNewlines)
                    requiredWindow=title.isEmpty ? nil : title
                } else { requiredWindow=nil }
                continue
            }
            if masked.range(of:#"(?i)^(?:open|launch|close|go to|navigate|edit|select|click|switch|activate)\b"#,options:.regularExpression) != nil {
                requiredWindow=nil;continue
            }
            guard masked.range(of:#"(?i)\b(?:if|unless|except|do not|don't|never|avoid|without|actually|instead|but|and|then|before|after|their)\b"#,options:.regularExpression)==nil else{continue}
            guard let prefix=part.range(of:#"(?i)^(?:set|change|rename)\s+(?:the\s+)?"#,options:.regularExpression) else{continue}
            let rest=part[prefix.upperBound...]
            guard let sep=rest.range(of:#"(?i)\s+to\s+"#,options:.regularExpression) else{continue}
            var name=String(rest[..<sep.lowerBound]).trimmingCharacters(in:.whitespacesAndNewlines)
            var requiresReference=false
            if let pronoun=name.range(of:#"(?i)^its\s+"#,options:.regularExpression) {
                requiresReference=true
                name=String(name[pronoun.upperBound...])
            }
            var value=String(rest[sep.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines)
            guard !normalize(name).isEmpty,!value.isEmpty,value.utf16.count<=128 else{continue}
            if let first=value.first,first=="\""||first=="“" {
                let end:Character=first=="“" ? "”" : "\""
                if let last=value.last, ".!?".contains(last), value.dropLast().last==end {value.removeLast()}
                guard value.last==end && value.count>1 else{continue}
                value=String(value.dropFirst().dropLast())
            } else {
                if value.hasSuffix(".")||value.hasSuffix("?")||value.hasSuffix("!") {value.removeLast()}
                guard value.range(of:#"[\"“”]"#,options:.regularExpression)==nil else{continue}
            }
            guard !value.isEmpty,value.rangeOfCharacter(from:.controlCharacters)==nil else{continue}
            // A following non-imperative fragment might be a truncated value.
            if index+1<parts.count {
                let next=parts[index+1]
                guard next.range(of:#"(?i)^(?:(?:and then|then|and)\s+)?(?:set|change|rename|replace|click|turn|enable|disable|select|press|save|apply|open|close|type|fill|switch|edit|mark|move|check|uncheck|leave|do not|don't)\b"#,options:.regularExpression) != nil else{continue}
            }
            answer.append(.init(label:name,value:value,requiredWindow:requiredWindow,requiresReference:requiresReference,clauseIndex:index))
        }
        // A correction or negated repeat is not independent authorization.
        if parts.contains(where:{$0.range(of:#"(?i)^(?:actually|wait|instead|rather|scratch that|never mind|no\b)"#,options:.regularExpression) != nil}) {return []}
        return answer
    }
    public static func assignments(_ goal:String, windows:[Planner.DesktopWindowSummary]=[], verifiedRow:String?=nil)->[Assignment] {
        recognized(goal).filter{ a in
            if let title=a.requiredWindow {return windowMatches(title,windows:windows)}
            if a.requiresReference {return verifiedRow.map{RowReference.userNamed(entity:$0,goal:goal)} ?? false}
            return true
        }
    }
    /// Completion is only for a whole, standalone named literal assignment.
    /// A correctly written field does not prove a compound task.
    public static func standaloneAssignment(_ goal:String)->Assignment? {
        let raw=Intent.requestText(goal).trimmingCharacters(in:.whitespacesAndNewlines)
        let parts=UserClauseTokenizer.split(raw)
        guard parts.count==1,let only=parts.first,only==raw,
              raw.range(of:#"(?i)^(?:set|change|rename)\s+(?:the\s+)?\S.+?\s+to\s+\S.+$"#,options:.regularExpression) != nil else{return nil}
        let outside=raw.replacingOccurrences(of:#"\"[^\"]*\"|“[^”]*”"#,with:"<literal>",options:.regularExpression)
        guard outside.range(of:#"(?i)\b(?:and|then|but|after|before|if|unless|except|without|actually|instead|wait|not|never|only|its|their|it|them|save|submit|apply|click|open|close)\b|不要|如果|然后|接着|保存|提交"#,options:.regularExpression)==nil else{return nil}
        let found=recognized(raw)
        guard found.count==1,let a=found.first,a.requiredWindow==nil,!a.requiresReference else{return nil}
        return a
    }
    public static func permits(target:String,value:String,goal:String,windows:[Planner.DesktopWindowSummary]=[],verifiedRow:String?=nil)->Bool {
        let parsed=recognized(goal)
        let available=assignments(goal,windows:windows,verifiedRow:verifiedRow)
        let matching=parsed.filter{normalize($0.label)==normalize(target)}
        if !matching.isEmpty {
            return available.contains{normalize($0.label)==normalize(target) && $0.value==value}
        }
        // If a literal was explicitly assigned to another named field, a
        // model cannot repurpose it to an unrelated target.
        return !parsed.contains{$0.value==value}
    }
}
