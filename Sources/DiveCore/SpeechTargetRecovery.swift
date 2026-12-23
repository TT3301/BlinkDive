import Foundation

/// Conservative, screen-local recovery for an explicit spoken click whose exact
/// target was not found. It proposes a correction, never executes it.
public enum SpeechTargetRecovery {
    public static func candidate(_ spoken: String, labels: [Label]) -> Label? {
        guard case .click(let raw) = Intent.parse(spoken),
              !AppPreferencesStore.holdsForReview(raw),
              !TargetEvidence.requiresPrivateInput(raw) else { return nil }
        let query = normalize(raw)
        guard query.count >= minimumLength(query), query.count <= 64, !query.contains(where: { $0.isNumber }),
              !labels.contains(where: { normalize($0.text) == query }) else { return nil }
        let eligible = labels.filter {
            ["AXButton", "AXLink", "AXTab", "AXMenuButton"].contains($0.actionRole ?? "") &&
            !AppPreferencesStore.holdsForReview($0.text) &&
            !$0.text.contains(where: { $0.isNumber }) &&
            !($0.isChecked ?? false) && !$0.hasCompetingControl(in: labels)
        }
        let ranked = eligible.compactMap { label -> (Label, Double)? in
            let name = normalize(label.text)
            guard name.count >= minimumLength(name), name.count <= 64 else { return nil }
            return (label, similarity(query, name))
        }.sorted { $0.1 > $1.1 }
        guard let top = ranked.first, top.1 >= 0.76,
              ranked.dropFirst().first.map({ top.1 - $0.1 >= 0.12 }) ?? true,
              labels.filter({ normalize($0.text) == normalize(top.0.text) }).count == 1
        else { return nil }
        return top.0
    }

    private static func minimumLength(_ text: String) -> Int {
        text.unicodeScalars.allSatisfy { (0x3400...0x9fff).contains($0.value) } ? 2 : 4
    }

    private static func similarity(_ left: String, _ right: String) -> Double {
        let a = Array(left), b = Array(right)
        let d = distance(a,b)
        // At most one edit for short labels, two for longer labels. No substring guessing.
        if d <= (max(a.count,b.count) >= 9 ? 2 : 1) {
            let score = 1 - Double(d) / Double(max(a.count,b.count))
            if score >= 0.76 { return score }
        }
        // Mandarin homophones: propose only an exact phonetic match. The
        // uniqueness margin and mandatory visual review still apply.
        if left.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }),
           right.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }),
           let l = left.applyingTransform(.mandarinToLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false),
           let r = right.applyingTransform(.mandarinToLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false),
           normalize(l) == normalize(r) { return 0.88 }
        return 0
    }

    private static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var prior = Array(0...b.count), older = prior
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(prior[j] + 1, current[j-1] + 1, prior[j-1] + (a[i-1] == b[j-1] ? 0 : 1))
                if i > 1, j > 1, a[i-1] == b[j-2], a[i-2] == b[j-1] {
                    current[j] = min(current[j], older[j-2] + 1)
                }
            }
            older = prior; prior = current
        }
        return prior[b.count]
    }
}
