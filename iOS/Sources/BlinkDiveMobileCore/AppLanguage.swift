import Foundation

public enum AppLanguage: String {
    case system, english, simplified, traditional

    public func locale(preferred: String = Locale.preferredLanguages.first ?? Locale.current.identifier) -> Locale {
        switch self {
        case .system: Locale(identifier: preferred)
        case .english: Locale(identifier: "en-US")
        case .simplified: Locale(identifier: "zh-CN")
        case .traditional: Locale(identifier: "zh-TW")
        }
    }

    public var replyInstruction: String {
        let language = locale().language
        let name: String
        if language.languageCode?.identifier == "zh" {
            name = language.script?.identifier == "Hant" ? "Traditional Chinese" : "Simplified Chinese"
        } else {
            name = locale().identifier
        }
        return "Reply in \(name) unless the user requests another language."
    }
}
