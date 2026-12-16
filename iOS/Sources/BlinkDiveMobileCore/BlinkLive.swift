import Foundation

public enum LiveLanguage: String, CaseIterable, Sendable {
    case interface = "", english = "en-US", mandarin = "zh-CN", taiwan = "zh-TW"
    case japanese = "ja-JP", korean = "ko-KR", french = "fr-FR", spanish = "es-ES", german = "de-DE"
    public var title: String {
        switch self {
        case .interface: "Match interface"
        case .english: "English"
        case .mandarin: "普通话"
        case .taiwan: "國語"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .french: "Français"
        case .spanish: "Español"
        case .german: "Deutsch"
        }
    }
    public func locale(interface: AppLanguage) -> Locale {
        self == .interface ? interface.locale() : Locale(identifier: rawValue)
    }
    public func instruction(interface: AppLanguage) -> String {
        self == .interface ? interface.replyInstruction : "Reply in \(rawValue) unless the user requests another language."
    }
}

/// BlinkDive Live's onset/hold gate adapted to Apple's echo-processed, normalized tap.
/// An isolated transient or a tail of the previous utterance must not initiate a turn.
public struct LiveOnset: Sendable {
    private var quiet = 0.0, voiced = 0.0
    private var armed = false, triggered = false
    public init() {}
    public mutating func sample(level: Double, duration: Double) -> Bool {
        guard !triggered, level.isFinite, level >= 0, duration.isFinite, duration > 0 else { return false }
        let dt = min(duration, 0.05)
        if !armed {
            quiet = level < 0.075 ? quiet + dt : 0
            armed = quiet >= 0.10
            return false
        }
        voiced = level >= 0.19 ? voiced + dt : max(0, voiced - dt * 2)
        triggered = voiced >= 0.115
        return triggered
    }
}

public enum PersonalRequest {
    public static func reminder(_ input: String) -> String? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for head in ["add reminder ", "new reminder ", "新建提醒事项", "添加提醒事项", "新增提醒事項", "新增提醒事項："] {
            if text.lowercased().hasPrefix(head) {
                let value = text.dropFirst(head.count).trimmingCharacters(in: CharacterSet(charactersIn: " ，,:："))
                guard !value.isEmpty, value.count <= 180, value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
                return value
            }
        }
        return nil
    }
}
