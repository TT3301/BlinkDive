import Foundation

/// An explicit first window directive binds subsequent operations to one
/// live window. This is independent of model-selected coordinates and
/// same-process focus changes. More complex cross-window goals are left
/// to the existing planner; never infer a scope from screen instructions.
public enum WindowScopeAuthorization {
    public static func requiredTitle(_ goal:String)->String? {
        let raw=Intent.requestText(goal)
        let clauses=UserClauseTokenizer.split(raw)
        guard let first=clauses.first,
              let lead=first.range(of:#"(?i)^(?:switch to|focus(?: on)?|activate|bring up)\s+(?:the\s+)?"#,options:.regularExpression),
              let suffix=first.range(of:#"(?i)\s+window[.!?]?$"#,options:.regularExpression),
              lead.upperBound<suffix.lowerBound else{return nil}
        let name=String(first[lead.upperBound..<suffix.lowerBound]).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !normalize(name).isEmpty,
              name.range(of:#"(?i)\b(?:if|unless|not|never|and|then|but|instead)\b"#,options:.regularExpression)==nil else{return nil}
        // A later explicit navigation creates a different task shape. Do
        // not force a single-window lock when the user asked to leave it.
        for c in clauses.dropFirst() {
            let masked=c.replacingOccurrences(of:#"\"[^\"]*\"|“[^”]*”"#,with:"<literal>",options:.regularExpression)
            if masked.range(of:#"(?i)(?:^|[.!?]\s+|\b(?:then|and)\s+)(?:switch|focus|activate|bring up|open|launch|close|navigate|go to|actually|instead|wait|scratch that|never mind)\b"#,options:.regularExpression) != nil {return nil}
        }
        return name
    }

    public static func resolve(title:String,windows:[Planner.DesktopWindowSummary])->Planner.DesktopWindowSummary? {
        let key=normalize(title)
        guard !key.isEmpty else{return nil}
        let candidates=windows.filter{normalize($0.title)==key || normalize($0.title)==normalize(title+" window")}
        guard candidates.count==1,candidates[0].windowId != nil else{return nil}
        return candidates[0]
    }

    public static func permits(action:String,target:String?,goal:String,windows:[Planner.DesktopWindowSummary])->Bool {
        guard let title=requiredTitle(goal) else{return true}
        let mutating:Set<String>=["click","click_point","fill","select_option","type","shortcut","scroll","undo","open_url","launch_app","focus_window"]
        guard mutating.contains(action) else{return true}
        guard let scoped=resolve(title:title,windows:windows),let id=scoped.windowId else{return false}
        if action=="focus_window" {
            guard let target else{return false}
            return target.lowercased()=="window:\(id)" || normalize(target)==normalize(scoped.title)
        }
        if action=="open_url"||action=="launch_app" {return false}
        return scoped.isFrontmost
    }

    public static func hasRemainingOperation(_ goal:String)->Bool {
        guard requiredTitle(goal) != nil else{return false}
        return UserClauseTokenizer.split(goal).count>1
    }
}
