import Foundation

/// Facts supplied by the user's command and the current observation, not
/// guessed targets. Conservative fast path for a literal single control
/// request, plus authorization of browser navigation and undo.
public enum ExplicitActionGuard {
    public enum Choice: Equatable {
        case click(Int), fill(Int, String), selectOption(Int,String), ambiguous(String), already(String), none
    }
    private static let roles: Set<String> = [
        "AXButton","AXLink","AXRadioButton","AXCheckBox","AXMenuButton",
        "AXPopUpButton","AXTab","AXMenuItem","AXDisclosureTriangle","AXIncrementor"
    ]
    private static func words(_ text: String) -> [String] {
        text.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
    private static func containsPhrase(_ text: String, _ phrase: String) -> Bool {
        let a = words(text), b = words(phrase)
        guard !b.isEmpty, b.count <= a.count else { return false }
        return (0...(a.count-b.count)).contains { Array(a[$0..<($0+b.count)]) == b }
    }
    private static func firstSeparator(_ request:String) -> String.Index? {
        var quote:Character?
        for i in request.indices {
            let c=request[i]
            if let q=quote {
                if c==q { quote=nil }
            } else if c=="\"" || c=="“" {
                quote = c=="“" ? "”" : "\""
            } else if ",;，；".contains(c) { return i }
        }
        return nil
    }
    /// Only the first independent clause may drive a direct one-step action.
    /// Negated-only clauses cannot authorize actions; never read page text as instruction.
    public static func firstPositiveClause(_ goal: String) -> String? {
        let request = Intent.requestText(goal)
        // An explicitly corrected first instruction is not authority. Leave
        // interpretation to the planner; never execute its earlier clause.
        if request.range(of:#"(?i)(?:[,;.!?，；。！？]\s*|\b(?:but|and)\s+)(?:actually|wait|no[, ]|rather|instead|scratch that|never mind|等一下|等等|不对|不對|算了|改成|其实|其實)"#,options:.regularExpression) != nil { return nil }
        guard let positive=UserClauseTokenizer.split(request).first else{return nil}
        if positive.range(of:#"(?i)^(?:do not|don't|never|avoid|without|不要|别|別|不许|不許)"#,options:.regularExpression) != nil { return nil }
        if positive.range(of:#"(?i)\b(?:do not|don't|not|never|without)\b|不要|不要点|不要點"#,options:.regularExpression) != nil { return nil }
        return positive.isEmpty ? nil : positive
    }
    public static func permitsUndo(_ goal: String) -> Bool {
        // Explicit positive undo at a clause or sentence boundary. The
        // model cannot manufacture authority from a negated mention.
        let text = Intent.requestText(goal)
        return text.range(of:#"(?i)(?:^|[,;.!?，；。！？]\s*)(?:please\s+)?(?:undo|revert|roll back)(?:\b|$)|(?:^|[,;.!?，；。！？]\s*)(?:撤销|撤銷|撤回)"#,options:.regularExpression) != nil
    }
    /// Full URL/path must be user-provided, or an exact known-site alias.
    /// Merely seeing a URL on the screen never authorizes opening it.
    public static func permitsURL(_ url: String, goal: String) -> Bool {
        guard let actual = URLComponents(string:url), ["http","https"].contains(actual.scheme?.lowercased() ?? ""),
              actual.host?.isEmpty == false, actual.user == nil, actual.password == nil else { return false }
        guard let positive = firstPositiveClause(goal) else { return false }
        func equivalent(_ a: URLComponents, _ b: URLComponents) -> Bool {
            a.scheme?.lowercased()==b.scheme?.lowercased() &&
            a.host?.lowercased()==b.host?.lowercased() &&
            a.port==b.port && (a.percentEncodedPath.isEmpty ? "/" : a.percentEncodedPath)==(b.percentEncodedPath.isEmpty ? "/" : b.percentEncodedPath) &&
            a.percentEncodedQuery==b.percentEncodedQuery && a.percentEncodedFragment==b.percentEncodedFragment
        }
        if case .openAddress(let requested) = Intent.parse(positive),
           let expected = URLComponents(string:requested), equivalent(actual, expected) { return true }
        // Search exact URL tokens in the affirmative clause, not a substring
        // of a longer hostname or an argument containing a different path.
        for raw in positive.split(whereSeparator: { $0.isWhitespace }) {
            let token = String(raw).trimmingCharacters(in:CharacterSet(charactersIn:"\"'<>[]()"))
            let candidate = token.hasPrefix("http://") || token.hasPrefix("https://") ? token : "https://" + token
            if let target = URLComponents(string:candidate), target.host?.contains(".")==true, equivalent(actual,target) { return true }
        }
        return false
    }
    public static func permitsApplication(_ name: String, context: Planner.DesktopAgentContext) -> Bool {
        guard let positive = firstPositiveClause(context.goal) else { return false }
        guard positive.range(of:#"(?i)^(?:open|launch|start|use|switch|activate|bring|visit|go to)\b|^(?:打开|打開|启动|啟動|使用|切换|切換|访问|訪問)"#,options:.regularExpression) != nil else { return false }
        if containsPhrase(positive,name) { return true }
        if case .openApplication(let requested) = Intent.parse(positive),
           let resolved = ApplicationMatch.match(requested,in:context.installedApps),
           normalize(resolved)==normalize(name) { return true }
        // A unique installed-app alias such as a short browser name may be
        // explicit even if the model expands it to the full display name.
        for word in words(positive) where word.count>=3 {
            if let resolved = ApplicationMatch.match(word,in:context.installedApps),
               normalize(resolved)==normalize(name) { return true }
        }
        return false
    }

    private static func native(_ c: Planner.DesktopControlSummary)->Bool { c.actionable != false && (c.role.map(roles.contains) ?? false) }
    private static func nameCandidates(_ requested:String, controls:[Planner.DesktopControlSummary]) -> [Planner.DesktopControlSummary] {
        let key = normalize(requested)
        guard !key.isEmpty else { return [] }
        return controls.filter { native($0) && normalize($0.text)==key }
    }
    private static func uniqueLocation(_ candidates: [Planner.DesktopControlSummary]) -> Planner.DesktopControlSummary? {
        if candidates.count==1 { return candidates[0] }
        guard !candidates.isEmpty, let x=candidates[0].x,let y=candidates[0].y, candidates.allSatisfy({ c in
            guard let a=c.x,let b=c.y else{return false};return abs(a-x)<=6 && abs(b-y)<=6
        }) else{return nil}
        return candidates[0]
    }

    public static func directChoice(context: Planner.DesktopAgentContext) -> Choice {
        guard context.history.isEmpty, let rawClause=firstPositiveClause(context.goal) else { return .none }
        let clause=FieldAuthorization.canonicalAssignmentClause(rawClause)
        let controls=context.controls
        // Literal field assignments are resolved from the user's text and
        // current editable role, never from a model's guessed coordinate.
        // Do not split quoted values at commas, infer values, or authorize a
        // later operation to a different field by substring.
        var assignment: (target: String, value: String)?
        if case .typeIn(let value, let target, let submit) = Intent.parse(clause), !submit {
            assignment=(target,value)
        } else if let match=clause.range(of:#"(?i)^(?:set|change|rename)\s+(?:the\s+)?(.+?)\s+to\s+(.+)$"#,options:.regularExpression) {
            let raw=String(clause[match])
            let verb=raw.range(of:#"(?i)^(?:set|change|rename)\s+(?:the\s+)?"#,options:.regularExpression)!
            let rest=raw[verb.upperBound...]
            if let sep=rest.range(of:#"(?i)\s+to\s+"#,options:.regularExpression) {
                let target=String(rest[..<sep.lowerBound])
                let value=String(rest[sep.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines)
                assignment=(target,value)
            }
        }
        if let (target, rawValue)=assignment {
            let request=Intent.requestText(context.goal)
            // A separator followed by ordinary text may be part of the
            // requested value. Do not invent a shortened literal.
            let clauses=UserClauseTokenizer.split(request)
            if clauses.count>1 {
                let suffix=clauses[1]
                guard suffix.range(of:#"(?i)^(?:(?:and|then|and then)\s+)?(?:click|change|set|turn|enable|disable|select|press|save|apply|open|close|type|fill|switch|edit|mark|move|rename|check|uncheck)\b|^(?:然后|接着|并且)?(?:点击|设置|修改|选择|打开|关闭|保存|应用|输入)"#,options:.regularExpression) != nil else{return .none}
            }
            let code=normalize(target)
            let matches=controls.filter { $0.actionable != false && ["AXTextField","AXTextArea","AXComboBox","AXPopUpButton"].contains($0.role ?? "") && normalize($0.text)==code }
            // Quoted literals preserve interior punctuation. Unquoted values
            // may not contain a second imperative or dangling quotation.
            var value=rawValue
            if let first=value.first, ["\"","'","“","‘"].contains(String(first)) {
                let end:Character = first=="“" ? "”" : first=="‘" ? "’" : first
                if let last=value.last, ".!?".contains(last), value.dropLast().last==end { value.removeLast() }
                if value.last==end && value.count>1 { value=String(value.dropFirst().dropLast()) }
                else { return .none }
            } else {
                if value.range(of:#"(?i)\b(?:and|then|but|after|before|instead|without)\b|然后|接着|并且|但是|[\"“”‘’]"#, options:.regularExpression) != nil { return .none }
                if value.hasSuffix(".") || value.hasSuffix("?") || value.hasSuffix("!") { value.removeLast() }
            }
            guard !value.isEmpty, value.utf16.count <= 128,
                  value.rangeOfCharacter(from:.controlCharacters)==nil else{return .none}
            if let c=uniqueLocation(matches) {
                if c.assignmentSatisfied == true {
                    // Do not end a compound goal because its first literal
                    // assignment is already satisfied.
                    if UserClauseTokenizer.split(context.goal).count>1 { return .none }
                    return .already(c.text)
                }
                if c.role=="AXPopUpButton" {
                    return c.assignmentSatisfied==false ? .selectOption(c.id,value) : .none
                }
                return .fill(c.id,value)
            }
            if matches.count>1 { return .ambiguous(target) }
        }
        // An exact checkbox plus explicitly requested polarity is safe only
        // when current state is known; never infer state from button color.
        if let prefix=clause.range(of:#"(?i)^(turn off|turn on|disable|enable|uncheck|check)\s+(?:the\s+)?|^(关闭|關閉|开启|開啟|禁用|启用|啟用|取消勾选|取消勾選|勾选|勾選)"#,options:.regularExpression) {
            let op=String(clause[prefix]).lowercased()
            let wanted = !(op.contains("off") || op.contains("disable") || op.contains("uncheck") || op.contains("关闭") || op.contains("關閉") || op.contains("禁用") || op.contains("取消"))
            let target=String(clause[prefix.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines)
            let matches=nameCandidates(target,controls:controls).filter{$0.role=="AXCheckBox"}
            if let c=uniqueLocation(matches),let selected=c.selected {
                if selected==wanted {
                    if UserClauseTokenizer.split(context.goal).count>1 {return .none}
                    return .already(c.text)
                }
                return .click(c.id)
            }
            if matches.count>1 { return .ambiguous(target) }
        }
        // One exact click request, with no application or URL semantics.
        if case .click(let raw) = Intent.parse(clause) {
            let articleless=raw.replacingOccurrences(of:#"(?i)^(?:the|a)\s+"#,with:"",options:.regularExpression)
            let stripped=articleless.replacingOccurrences(of:#"(?i)\s+(?:button|control|link)$|(?:按钮|按鈕|控件|链接|連結)$"#,with:"",options:.regularExpression)
            let literal=nameCandidates(raw,controls:controls)
            let candidates=literal.isEmpty ? nameCandidates(stripped,controls:controls) : literal
            if let c=uniqueLocation(candidates) { return .click(c.id) }
            if candidates.count>1 { return .ambiguous(raw) }
        }
        // Generic button verb followed by a specific named item in its row.
        // Require the control label itself to be the first verb (not a
        // substring), and match exactly one row's positive context.
        let grouped=Dictionary(grouping:controls.filter(native),by:{normalize($0.text)})
        for (_,siblings) in grouped where siblings.count>1 {
            guard let first=siblings.first, let verb=words(first.text).first, words(first.text).count==1,
                  words(clause).first==verb else { continue }
            let contextual=siblings.filter { c in
                let nearby=c.nearby ?? controls.filter { evidence in
                    guard evidence.role == "AXStaticText",let y=c.y,let ey=evidence.y else{return false}
                    return abs(y-ey)<=34
                }.map(\.text)
                return nearby.contains{ $0.count >= 3 && normalize($0) != normalize(first.text) && containsPhrase(clause,$0) }
            }
            if let c=uniqueLocation(contextual) { return .click(c.id) }
            if contextual.count != 1 { return .ambiguous(first.text) }
        }
        return .none
    }
}
