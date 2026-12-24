import Foundation

/// Strictly parsed, user-authored sequence of literal UI operations.
/// Not a natural-language planner: unsupported or conditional goals fall back
/// to the regular planner. Every step must be confirmed by the runtime.
public struct LiteralSequence: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case fill, checkbox(Bool), click }
    public struct Step: Sendable, Equatable { public let clause: String; public let kind: Kind }
    public let steps: [Step]
    public private(set) var completed = 0
    public var current: Step? { completed < steps.count ? steps[completed] : nil }
    public var isComplete: Bool { completed == steps.count }

    @discardableResult public mutating func advance(verified: Bool) -> Bool {
        guard verified, current != nil else { return false }
        completed += 1
        return true
    }

    public static func parse(_ request: String) -> Self? {
        let raw=Intent.requestText(request).trimmingCharacters(in:.whitespacesAndNewlines)
        guard raw.count<=1000, !raw.isEmpty else{return nil}
        // Split only on punctuation outside matching double quotes. A comma
        // before an ordinary word may belong to a literal and is not a step.
        var parts=[String](), token="", quote:Character?=nil
        for c in raw {
            if let q=quote {
                token.append(c)
                if c==q { quote=nil }
            } else if c=="\"" || c=="“" {
                quote = c=="“" ? "”" : "\""
                token.append(c)
            } else if ",;，；".contains(c) {
                let part=token.trimmingCharacters(in:.whitespacesAndNewlines)
                guard !part.isEmpty else{return nil}
                parts.append(part);token=""
            } else { token.append(c) }
        }
        guard quote==nil else{return nil}
        parts.append(token.trimmingCharacters(in:.whitespacesAndNewlines))
        guard (2...8).contains(parts.count) else{return nil}
        var parsed=[Step]()
        for part in parts {
            var clause=part.replacingOccurrences(of:#"(?i)^(?:(?:and then|then|and)\s+|(?:然后|接着|并且))"#,with:"",options:.regularExpression)
                .trimmingCharacters(in:.whitespacesAndNewlines)
            // Conditional, negated, corrected, or referential requests cannot
            // be reduced safely to independent local operations.
            let outside=clause.replacingOccurrences(of:#"\"[^\"]*\"|“[^”]*”"#,with:"<literal>",options:.regularExpression)
            guard outside.range(of:#"(?i)\b(?:if|unless|except|only|don't|never|avoid|without|actually|instead|wait|but|and|then|before|after|it|its|them|their)\b|不要|如果|除非|除了|只要|等等|不对|算了|然后|接着|并且"#,options:.regularExpression)==nil else{return nil}
            clause=FieldAuthorization.canonicalAssignmentClause(clause)
            let classified=clause.replacingOccurrences(of:#"\"[^\"]*\"|“[^”]*”"#,with:"<literal>",options:.regularExpression)
            let kind:Kind
            if classified.range(of:#"(?i)^(?:set|change|rename)\s+(?:the\s+)?\S.+?\s+to\s+\S.+$"#,options:.regularExpression) != nil {
                kind = .fill
            } else if outside.range(of:#"(?i)^(?:turn off|disable|uncheck)\s+\S.+$|^(?:关闭|關閉|禁用|取消勾选|取消勾選).+$"#,options:.regularExpression) != nil {
                kind = .checkbox(false)
            } else if outside.range(of:#"(?i)^(?:turn on|enable|check)\s+\S.+$|^(?:开启|開啟|启用|啟用|勾选|勾選).+$"#,options:.regularExpression) != nil {
                kind = .checkbox(true)
            } else if outside.range(of:#"(?i)^click\s+\S.+$|^(?:点击|點擊).+$"#,options:.regularExpression) != nil {
                kind = .click
            } else if let prefix=clause.range(of:#"(?i)^(?:save|apply|submit|confirm|commit)\b"#,options:.regularExpression),
                      parsed.count==parts.count-1 {
                // Only the final explicitly requested commit may be reduced
                // to its literal button label. The runtime still verifies it.
                let verb=String(clause[prefix])
                let name=String(clause[prefix.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
                    .replacingOccurrences(of:#"(?i)^the\s+"#,with:"",options:.regularExpression)
                clause="click "+verb+(name.isEmpty ? "" : " "+name)
                kind = .click
            } else { return nil }
            parsed.append(Step(clause:clause,kind:kind))
        }
        return Self(steps:parsed)
    }
}
