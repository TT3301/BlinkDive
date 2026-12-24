import Foundation
import CryptoKit

/// Local advisory memory. Nothing here grants permission to issue an action.
/// Persist only keyed fingerprints and bounded evidence counts, never raw task text,
/// window titles, control labels, coordinates, screenshots or model responses.
@MainActor public final class DesktopExperience {
    public struct Candidate {
        public let id: Int
        public let text: String
        public let role: String
        public let checked: Bool?
        public init(id: Int, text: String, role: String, checked: Bool?) {
            self.id = id; self.text = text; self.role = role; self.checked = checked
        }
    }
    public struct Observation {
        fileprivate let generation: UUID
        fileprivate let keys: [Int:String]
        fileprivate let ruleKeys: [Int:String]
        fileprivate let context: String
        public func identity(for id: Int) -> String? { keys[id] }
    }
    public enum Outcome { case verified, transition, unchanged }
    private struct Entry: Codable {
        var verified = 0
        var transitions = 0
        var unchanged = 0
        var updated = Date()
    }
    private struct Rule: Codable {
        var positive = [String]()
        var negative = [String]()
        var updated = Date()
        var transferable: Bool { positive.count >= 2 && negative.isEmpty }
    }
    private struct State: Codable {
        var secret = Data()
        var entries = [String:Entry]()
        var rules: [String:Rule]? = [:]
    }
    public static let shared = DesktopExperience()
    private let defaults: UserDefaults
    private let storageKey: String
    private var state: State
    private var generation = UUID()
    public var enabled: Bool {
        get { defaults.object(forKey: storageKey + ".enabled") as? Bool ?? true }
        set {
            defaults.set(newValue, forKey: storageKey + ".enabled")
            generation = UUID()
        }
    }
    public init(defaults: UserDefaults = .standard, key: String = "BlinkDiveExperienceV1") {
        self.defaults = defaults; storageKey = key
        if let data = defaults.data(forKey: key), data.count < 512_000,
           let saved = try? JSONDecoder().decode(State.self, from: data),
           saved.secret.count == 32, saved.entries.count <= 256, (saved.rules?.count ?? 0) <= 256 {
            state = saved
        } else {
            state = State(secret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        }
    }
    private struct Archive: Codable {
        let format: String
        let version: Int
        let platform: String
        let payload: Data
        let sha256: String
    }
    public enum ArchiveError: LocalizedError {
        case invalid
        public var errorDescription: String? { "Invalid, incompatible, or damaged BlinkDive experience file." }
    }
    public static let archiveMaxBytes = 800_000
    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private static func validFingerprint(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func validated(_ candidate: State) -> Bool {
        let latest = Date().addingTimeInterval(300)
        guard candidate.secret.count == 32, candidate.entries.count <= 256,
              (candidate.rules?.count ?? 0) <= 128 else { return false }
        for (key, entry) in candidate.entries {
            guard validFingerprint(key), (0...20).contains(entry.verified),
                  (0...20).contains(entry.transitions), (0...20).contains(entry.unchanged),
                  entry.updated <= latest else { return false }
        }
        for (key, rule) in candidate.rules ?? [:] {
            guard validFingerprint(key), rule.updated <= latest,
                  rule.positive.count <= 8, rule.negative.count <= 8,
                  Set(rule.positive).count == rule.positive.count,
                  Set(rule.negative).count == rule.negative.count,
                  Set(rule.positive).isDisjoint(with: rule.negative),
                  (rule.positive + rule.negative).allSatisfy(validFingerprint) else { return false }
        }
        return true
    }
    /// A private portable backup of only bounded, keyed outcome fingerprints.
    /// Includes its fingerprint salt/key (not API keys or authentication credentials).
    /// The checksum detects corruption, not authenticity; imported advice is untrusted.
    public func exportArchive() throws -> Data {
        guard Self.validated(state) else { throw ArchiveError.invalid }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(state)
        let result = try encoder.encode(Archive(format: "BlinkDiveExperience", version: 1,
            platform: "macOS", payload: payload, sha256: Self.digest(payload)))
        guard result.count <= Self.archiveMaxBytes else { throw ArchiveError.invalid }
        return result
    }
    public func inspectArchive(_ data: Data) throws -> Int {
        let candidate = try Self.decodeArchive(data)
        return candidate.entries.count
    }
    private static func decodeArchive(_ data: Data) throws -> State {
        guard !data.isEmpty, data.count <= archiveMaxBytes,
              let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.format == "BlinkDiveExperience", archive.version == 1,
              archive.platform == "macOS", archive.payload.count <= 512_000,
              archive.sha256 == digest(archive.payload),
              let candidate = try? JSONDecoder().decode(State.self, from: archive.payload),
              validated(candidate) else { throw ArchiveError.invalid }
        return candidate
    }
    /// Replace, never merge unrelated fingerprint keys; invalidate in-flight observations.
    public func importArchive(_ data: Data) throws {
        var next = try Self.decodeArchive(data)
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        next.entries = next.entries.filter { $0.value.updated >= cutoff }
        next.rules = next.rules?.filter { $0.value.updated >= cutoff }
        let encoded = try JSONEncoder().encode(next)
        defaults.set(encoded, forKey: storageKey)
        guard defaults.data(forKey: storageKey) == encoded else { throw ArchiveError.invalid }
        state = next
        generation = UUID()
    }
    public func clear() {
        state = State(secret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        generation = UUID()
        defaults.removeObject(forKey: storageKey)
    }
    private static func canonical(_ s: String) -> String {
        s.precomposedStringWithCompatibilityMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!?,。！？"))
    }
    private static func eligible(_ s: String) -> Bool {
        !s.isEmpty && s.utf8.count <= 400 &&
        s.rangeOfCharacter(from: .controlCharacters) == nil &&
        !AppPreferencesStore.holdsForReview(s) &&
        s.range(of: #"(?i)password|passcode|secret|token|api[ _-]?key|credential|login|sign[ -]?in|https?://|@|\d{5,}|密码|密碼|验证码|驗證碼|登录|登入|付款|支付|转账|轉帳"#, options: .regularExpression) == nil
    }
    private func key(_ fields: [String]) -> String {
        let framed = fields.map { "\($0.utf8.count):\($0)" }.joined()
        return HMAC<SHA256>.authenticationCode(for: Data(framed.utf8), using: SymmetricKey(data: state.secret))
            .map { String(format: "%02x", $0) }.joined()
    }
    private static func description(_ c: Candidate) -> String {
        [canonical(c.text), c.role.lowercased(), c.checked.map { $0 ? "on" : "off" } ?? "?"]
            .map { "\($0.utf8.count):\($0)" }.joined()
    }
    public func observe(goal: String, app: String, scene: String = "", candidates: [Candidate]) -> Observation? {
        guard enabled, !app.isEmpty, Self.eligible(goal),
              !candidates.isEmpty, candidates.count <= 160 else { return nil }
        let goalKey = key(["goal", Self.canonical(goal), app.lowercased()])
        let layout = key(["layout", goalKey] + candidates.map(Self.description).sorted())
        let context = key(["context", layout, scene])
        let grouped = Dictionary(grouping: candidates, by: Self.description)
        var keys = [Int:String]()
        var ruleKeys = [Int:String]()
        let roles = ["axbutton","axcheckbox","axradiobutton","axmenuitem","axlink","axtab","axdisclosuretriangle","axpopupbutton"]
        for (signature, matches) in grouped where matches.count == 1 {
            let c = matches[0]
            guard roles.contains(c.role.lowercased()), Self.eligible(c.text), c.checked != true else { continue }
            keys[c.id] = key(["candidate", context, signature])
            ruleKeys[c.id] = key(["rule", goalKey, signature])
        }
        return Observation(generation: generation, keys: keys, ruleKeys: ruleKeys, context: layout)
    }
    public func hint(_ observation: Observation?) -> String? {
        guard enabled, let observation, observation.generation == generation else { return nil }
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        let hints = observation.keys.sorted { $0.key < $1.key }.compactMap { id, key -> String? in
            let local = state.entries[key].flatMap { $0.updated >= cutoff ? $0 : nil }
            let rule = observation.ruleKeys[id].flatMap { state.rules?[$0] }.flatMap { $0.updated >= cutoff ? $0 : nil }
            if let e = local, e.unchanged >= 2 && e.unchanged >= e.verified + e.transitions {
                return "#\(id) previously produced no observed change; reconsider."
            }
            if let e = local, e.verified > e.unchanged { return "#\(id) was part of a previously verified task." }
            if let rule, rule.transferable, !rule.positive.contains(observation.context) {
                return "#\(id) matches a verified rule from multiple different layouts; recheck current state."
            }
            if let rule, !rule.negative.isEmpty, rule.positive.count >= 2 {
                return "#\(id) has conflicting prior outcomes; do not assume the rule transfers."
            }
            if let e = local, e.transitions >= 2 && e.unchanged == 0 { return "#\(id) previously changed the UI; outcome unverified." }
            return nil
        }
        guard !hints.isEmpty else { return nil }
        return "Local experience (advisory only; use current screen and safety checks): " + hints.prefix(4).joined(separator: " ")
    }
    public func priorities(_ observation: Observation?) -> [Int:Int] {
        guard enabled, let observation, observation.generation == generation else { return [:] }
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        var result = [Int:Int]()
        for (id, key) in observation.keys {
            let e = state.entries[key].flatMap { $0.updated >= cutoff ? $0 : nil }
            let rule = observation.ruleKeys[id].flatMap { state.rules?[$0] }.flatMap { $0.updated >= cutoff ? $0 : nil }
            if let e, e.unchanged >= 2 && e.unchanged >= e.verified + e.transitions { result[id] = -1 }
            else if let e, e.verified > e.unchanged { result[id] = 2 }
            else if rule?.transferable == true { result[id] = 1 }
        }
        return result
    }

    public func record(_ observation: Observation?, id: Int, outcome: Outcome) {
        guard enabled, let observation, observation.generation == generation,
              let key = observation.keys[id] else { return }
        var e = state.entries[key] ?? Entry()
        switch outcome {
        case .verified: e.verified = min(20, e.verified + 1)
        case .transition: e.transitions = min(20, e.transitions + 1)
        case .unchanged: e.unchanged = min(20, e.unchanged + 1)
        }
        e.updated = Date(); state.entries[key] = e
        if let ruleKey = observation.ruleKeys[id] {
            var rules = state.rules ?? [:]
            var rule = rules[ruleKey] ?? Rule()
            switch outcome {
            case .verified:
                if !rule.positive.contains(observation.context) { rule.positive.append(observation.context) }
                rule.negative.removeAll { $0 == observation.context }
            case .unchanged:
                if e.unchanged >= 2 {
                    if !rule.negative.contains(observation.context) { rule.negative.append(observation.context) }
                    rule.positive.removeAll { $0 == observation.context }
                }
            case .transition: break
            }
            rule.positive = Array(rule.positive.suffix(8)); rule.negative = Array(rule.negative.suffix(8))
            rule.updated = Date()
            rules[ruleKey] = rule
            state.rules = Dictionary(uniqueKeysWithValues: rules.filter { $0.value.updated >= Date().addingTimeInterval(-30 * 86400) }
                .sorted { $0.value.updated > $1.value.updated }.prefix(128).map { ($0.key,$0.value) })
        }
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        state.entries = Dictionary(uniqueKeysWithValues: state.entries.filter { $0.value.updated >= cutoff }
            .sorted { $0.value.updated > $1.value.updated }.prefix(256).map { ($0.key, $0.value) })
        if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: storageKey) }
    }
    /// User-supplied exact visible label; never treat a model's "done" as evidence.
    public static func finalEvidence(_ goal: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?i)(?:\b(?:then|and)\s+verify\s+|[,;]\s*verify\s+|然后(?:验证|确认)\s*|然後(?:驗證|確認)\s*)(?:"([^"\r\n]+)"|“([^”\r\n]+)”|([^,;\r\n]+))\s*[.!?。！？]?$"#),
              let m = regex.firstMatch(in: goal, range: NSRange(goal.startIndex..., in: goal)) else { return nil }
        for i in 1...3 {
            if let range = Range(m.range(at: i), in: goal) {
                let label = String(goal[range]).trimmingCharacters(in: CharacterSet(charactersIn: " .!?。！？"))
                return (2...100).contains(label.count) ? label : nil
            }
        }
        return nil
    }
}
