import Foundation

/// General desktop observation: retain editable and actionable controls before OCR text,
/// and re-identify targets using the same visible location and role, not a global label lookup.
public enum AgentObservation {
    public static func prioritized(_ labels: [Label], goal: String = "", limit: Int = 96) -> [Label] {
        guard limit > 0 else { return [] }
        let actionable = labels.filter { $0.actionRole != nil || $0.isEditableTarget }
        let evidence = labels.filter { $0.actionRole == nil && !$0.isEditableTarget }
        let goalTokens = Set(goal.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.count >= 3 }.map(String.init))
        func ranked(_ group: [Label]) -> [Label] {
            guard !goalTokens.isEmpty else { return group }
            return group.enumerated().sorted { lhs, rhs in
                func score(_ label: Label) -> Int {
                    let tokens = Set(label.text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
                    return tokens.intersection(goalTokens).count * 4 + (label.isFocused == true ? 2 : 0)
                }
                let a = score(lhs.element), b = score(rhs.element)
                return a == b ? lhs.offset < rhs.offset : a > b
            }.map(\.element)
        }
        // Keep at least a bounded slice of noninteractive evidence; otherwise a large
        // toolbar can consume the entire observation budget. Preserve all controls
        // unless the overall cap requires balancing the two groups.
        let evidenceReserve = min(evidence.count, max(0, limit / 4))
        let controls = Array(ranked(actionable).prefix(limit - evidenceReserve))
        return controls + Array(ranked(evidence).prefix(limit - controls.count))
    }

    /// Supply local row context for duplicate buttons and editors. Nearby
    /// noninteractive text remains evidence, never a replacement click target.
    public static func nearbyEvidence(for target: Label, in labels: [Label], limit: Int = 3) -> [String] {
        guard limit > 0, target.actionRole != nil else { return [] }
        let duplicated = labels.filter { $0.actionRole == target.actionRole && normalize($0.text) == normalize(target.text) }.count > 1
        guard duplicated || target.isEditableTarget else { return [] }
        let vicinity = max(220, min(520, target.rect.width * 3))
        let candidates = labels.filter { label in
            guard label.actionRole == nil, !label.isEditableTarget,
                  normalize(label.text) != normalize(target.text),
                  !label.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  label.text.count <= 120 else { return false }
            let vertical = abs(label.rect.midY - target.rect.midY)
            let horizontal = abs(label.rect.midX - target.rect.midX)
            let allowedY = max(12, min(34, (target.rect.height + label.rect.height) / 2))
            return vertical <= allowedY && horizontal <= vicinity && !target.rect.intersects(label.rect)
        }.sorted { a, b in
            let aScore = abs(a.rect.midY - target.rect.midY) * 4 + abs(a.rect.midX - target.rect.midX)
            let bScore = abs(b.rect.midY - target.rect.midY) * 4 + abs(b.rect.midX - target.rect.midX)
            return aScore == bScore ? a.rect.midX < b.rect.midX : aScore < bScore
        }
        var seen = Set<String>()
        return candidates.compactMap { label in
            let key = normalize(label.text)
            return seen.insert(key).inserted ? label.text : nil
        }.prefix(limit).map { $0 }
    }

    public static func revalidate(_ target: Label, candidates: [Label], tolerance: CGFloat = 5) -> Label? {
        let center = CGPoint(x: target.rect.midX, y: target.rect.midY)
        let matches = candidates.filter { candidate in
            normalize(candidate.text) == normalize(target.text) &&
            candidate.actionRole == target.actionRole &&
            candidate.semanticRole == target.semanticRole &&
            candidate.isChecked == target.isChecked &&
            candidate.rect.insetBy(dx: -tolerance, dy: -tolerance).contains(center) &&
            target.rect.insetBy(dx: -tolerance, dy: -tolerance).contains(CGPoint(x: candidate.rect.midX, y: candidate.rect.midY))
        }
        return matches.count == 1 ? matches[0] : nil
    }

    public static func actionKey(_ label: Label, windowID: UInt32) -> String {
        "\(windowID):\(normalize(label.text)):\(label.actionRole ?? label.semanticRole ?? "ocr"):\(Int(label.rect.midX.rounded())):\(Int(label.rect.midY.rounded()))"
    }
}
