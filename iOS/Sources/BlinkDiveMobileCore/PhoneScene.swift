import Foundation

/// A bounded, privacy-conscious description of actionable controls visible when
/// a reviewed phone task stops. It is diagnostic context for a new owner-approved
/// plan, never proof that an action happened.
public struct PhoneScene: Codable, Equatable, Sendable {
    public struct Element: Codable, Equatable, Sendable {
        public let kind: String
        public let label: String
        public let x: Int
        public let y: Int
        public let width: Int
        public let height: Int

        public init(kind: String, label: String, x: Int, y: Int, width: Int, height: Int) {
            self.kind = kind
            self.label = label
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public let elements: [Element]
    public let truncated: Bool

    public init(elements: [Element], truncated: Bool) {
        self.elements = elements
        self.truncated = truncated
    }

    public var promptLines: [String] {
        elements.map { element in
            "\(element.kind) \"\(element.label)\" at \(element.x),\(element.y) \(element.width)x\(element.height)"
        }
    }

    public var prompt: String {
        (["Visible controls, normalized to a 1000x1000 screen:"] + promptLines).joined(separator: "\n")
    }

    public static func sanitized(kind: String, label: String, frame: CGRect, in bounds: CGRect) -> Element? {
        let clean = label.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean.utf16.count <= 96,
              clean.rangeOfCharacter(from: .controlCharacters.union(.illegalCharacters)) == nil,
              frame.size.width > 0, frame.size.height > 0,
              frame.origin.x < bounds.origin.x + bounds.size.width,
              frame.origin.x + frame.size.width > bounds.origin.x,
              frame.origin.y < bounds.origin.y + bounds.size.height,
              frame.origin.y + frame.size.height > bounds.origin.y,
              bounds.size.width > 0, bounds.size.height > 0 else { return nil }
        func normalized(_ value: CGFloat, _ scale: CGFloat) -> Int {
            max(0, min(1000, Int((value / scale * 1000).rounded())))
        }
        return Element(kind: kind, label: String(clean.prefix(96)),
                       x: normalized(frame.origin.x + frame.size.width / 2, bounds.size.width),
                       y: normalized(frame.origin.y + frame.size.height / 2, bounds.size.height),
                       width: normalized(frame.size.width, bounds.size.width), height: normalized(frame.size.height, bounds.size.height))
    }
}
