import Foundation

/// Parse user-authored clause boundaries without splitting quoted literals,
/// decimal points, domain names, or abbreviated names. Sentence punctuation
/// is a boundary only when the following text begins an explicit command.
public enum UserClauseTokenizer {
    private static let nextAction = #"(?i)^(?:(?:and then|then|and|please)\s+)?(?:click|open|launch|close|switch|focus|activate|bring up|navigate|go to|set|change|rename|replace|type|fill|enter|turn|enable|disable|check|uncheck|mark|edit|select|press|undo|revert|roll back|save|apply|submit|commit|finish|confirm|leave|do not|don't|never|avoid|actually|wait|instead|rather|scratch that|never mind)\b|^(?:然后|接着|并且)?(?:点击|打开|关闭|切换|设置|修改|输入|选择|保存|提交|应用|不要|等等|不对)"#
    public static func split(_ raw:String)->[String] {
        let text=Intent.requestText(raw)
        let chars=Array(text)
        var quote:Character?,token="",parts=[String]()
        func flush() {
            let value=token.trimmingCharacters(in:.whitespacesAndNewlines)
            if !value.isEmpty {parts.append(value)}
            token=""
        }
        for (i,c) in chars.enumerated() {
            if let q=quote {
                token.append(c)
                if c==q {quote=nil}
                continue
            }
            if c=="\"" || c=="“" {
                quote=c=="“" ? "”" : "\"";token.append(c);continue
            }
            if ",;，；".contains(c) {flush();continue}
            if ".!?。！？\n".contains(c),i+1<chars.count {
                let following=chars[i+1]
                let permitsBoundary = following.isWhitespace || "。！？\n".contains(c)
                if permitsBoundary {
                    let rest=String(chars[(i+1)...]).trimmingCharacters(in:.whitespacesAndNewlines)
                    if rest.range(of:nextAction,options:.regularExpression) != nil {flush();continue}
                }
            }
            token.append(c)
        }
        guard quote==nil else{return []}
        flush()
        return parts
    }
}
