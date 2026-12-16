import Foundation

/// Deterministic application-name matching. Never guesses between multiple apps.
public enum ApplicationMatch {
    public static func validRequest(_ name: String) -> Bool {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !value.isEmpty && value.utf16.count <= 80 &&
            value.rangeOfCharacter(from: .controlCharacters) == nil &&
            !value.contains("/") && !value.contains("\\")
    }

    public static func exactMatch(_ request: String, in applications: [String]) -> String? {
        let wanted = key(request)
        guard !wanted.isEmpty else { return nil }
        return applications.map { $0.deletingAppSuffix }
            .first { key($0) == wanted }
    }

    public static func match(_ request: String, in applications: [String]) -> String? {
        let wanted = key(request)
        guard !wanted.isEmpty else { return nil }
        let names = applications.map { $0.deletingAppSuffix }.filter { !$0.isEmpty }
        let pairs = names.map { (name: $0, key: key($0)) }.filter { !$0.key.isEmpty }
        if let exact = pairs.first(where: { $0.key == wanted }) { return exact.name }
        let prefix = pairs.filter { $0.key.hasPrefix(wanted) }.map(\.name)
        if Set(prefix).count == 1 { return prefix[0] }
        let contained = pairs.filter { $0.key.contains(wanted) }.map(\.name)
        return Set(contained).count == 1 ? contained[0] : nil
    }

    private static func key(_ value: String) -> String {
        value.deletingAppSuffix.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                        locale: Locale(identifier: "en_US_POSIX"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

private extension String {
    var deletingAppSuffix: String {
        lowercased().hasSuffix(".app") ? String(dropLast(4)) : self
    }
}
