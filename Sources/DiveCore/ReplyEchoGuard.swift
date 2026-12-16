import Foundation

/// Rejects the recognizer's own spoken reply while that reply is playing.
/// Recognition can start after the first words, so a contiguous slice is
/// accepted rather than only a prefix of the whole reply.
public struct ReplyEchoGuard: Sendable {
    private var reply = [String]()
    private var active = false

    public init() {}

    public mutating func start(_ text: String) {
        reply = Self.tokens(in: text)
        active = !reply.isEmpty
    }

    public mutating func stop() {
        reply = []
        active = false
    }

    public func isEcho(_ transcript: String) -> Bool {
        guard active else { return false }
        let heard = Self.tokens(in: transcript)
        guard !heard.isEmpty, heard.count <= reply.count else { return false }
        for offset in 0...(reply.count - heard.count) {
            var matches = true
            for index in heard.indices {
                let expected = reply[offset + index]
                let actual = heard[index]
                if index == heard.index(before: heard.endIndex) {
                    matches = actual == expected || (heard.count > 1 && expected.hasPrefix(actual))
                } else {
                    matches = actual == expected
                }
                if !matches { break }
            }
            if matches { return true }
        }
        return false
    }

    private static func tokens(in text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}
