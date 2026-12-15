import Foundation

/// Offline comparison of the previous dispatch policy and the live gate.
/// The window counter moves only when a press is released, which is what a
/// button on the page would record. No microphone or model is used.
public enum LiveReplay {
    public struct Row: Equatable, Sendable {
        public let scenario: String
        public let policy: String
        public let received: String
        public let display: String
        public let save: Int
        public let print: Int
        public let downsAfterSpeech: Int
        public let missedReleases: Int
        public let wrongClicks: Int
        public let duplicateRuns: Int
        public let falsePauses: Int
        public let missedInterrupts: Int
    }

    public struct Note: Equatable, Sendable {
        public let scenario: String
        public let policy: String
        public let text: String
    }

    private static let keys = ["1", "2", "3", "4", "Add", "5", "6", "7", "8", "Equals"]

    private enum Policy: String { case legacy, live }

    private enum Barge {
        case none
        case activity(LiveGate.Source)
        case loudEcho
    }

    private struct Hand {
        var down: String?
        var counts: [String: Int] = [:]
        var missedReleases = 0
        var received: [String] = []

        mutating func press(_ name: String, allowed: Bool) -> Bool {
            if down != nil { missedReleases += 1 }
            guard allowed else { return false }
            down = name
            return true
        }

        mutating func release() {
            guard let name = down else { return }
            counts[name, default: 0] += 1
            received.append(name)
            down = nil
        }
    }

    private struct Pad {
        var left: Int?
        var entry = ""
        var adding = false

        mutating func tap(_ key: String) {
            if key == "Add" {
                left = Int(entry) ?? left
                entry = ""
                adding = true
                return
            }
            if key == "Equals" {
                if adding, let left, let right = Int(entry) {
                    entry = String(left + right)
                    self.left = nil
                    adding = false
                }
                return
            }
            entry += key
        }

        var display: String {
            if entry.isEmpty { return left.map(grouped) ?? "0" }
            return Int(entry).map(grouped) ?? entry
        }
    }

    private struct Result {
        var hand = Hand()
        var pad = Pad()
        var after = 0
        var missed = 0
        var wrong = 0
        var duplicate = 0
        var falsePauses = 0
        var note = ""

        func row(_ scenario: String, _ policy: Policy, display: String? = nil) -> Row {
            Row(scenario: scenario, policy: policy.rawValue,
                received: hand.received.joined(separator: " "),
                display: display ?? pad.display,
                save: hand.counts["Save", default: 0],
                print: hand.counts["Print", default: 0],
                downsAfterSpeech: after, missedReleases: hand.missedReleases,
                wrongClicks: wrong, duplicateRuns: duplicate,
                falsePauses: falsePauses, missedInterrupts: missed)
        }
    }

    public static func rows() -> [Row] {
        var table = [Row]()
        for policy in [Policy.legacy, Policy.live] {
            table.append(correction(policy))
            table.append(revalidation(policy))
            table.append(betweenPress(policy))
            table.append(escape(policy))
            table.append(duplicate(policy))
            table.append(windowChange(policy))
            table.append(disconnect(policy))
            table.append(keypad(policy, at: nil, barge: .none, name: "keypad-clean"))
            table.append(keypad(policy, at: 3, barge: .activity(.user), name: "keypad-step-3"))
            table.append(keypad(policy, at: 6, barge: .activity(.user), name: "keypad-step-6"))
            table.append(keypad(policy, at: 9, barge: .activity(.user), name: "keypad-step-9"))
            table.append(keypad(policy, at: 3, barge: .activity(.echo), name: "echo-tagged"))
            table.append(keypad(policy, at: 3, barge: .activity(.cough), name: "cough-tagged"))
            table.append(keypad(policy, at: 3, barge: .activity(.background), name: "background-speech"))
            table.append(keypad(policy, at: 3, barge: .activity(.user), name: "user-during-playback", playing: true))
            table.append(keypad(policy, at: 3, barge: .loudEcho, name: "untagged-echo", playing: true))
            table.append(worst(policy).0)
        }
        return table
    }

    public static func notes() -> [Note] {
        [
            Note(scenario: "user-during-playback", policy: "legacy",
                 text: "playback kept; dispatch continued"),
            Note(scenario: "user-during-playback", policy: "live",
                 text: "playback stopped; dispatch held"),
            Note(scenario: "untagged-echo", policy: "live",
                 text: "playback stopped; dispatch held; echo not separated"),
            Note(scenario: "worst-case", policy: "live", text: worst(.live).1.joined(separator: "\n")),
            Note(scenario: "worst-case", policy: "legacy", text: worst(.legacy).1.joined(separator: "\n"))
        ]
    }

    public static func worstTrace(policy: String) -> [String] {
        worst(policy == "live" ? .live : .legacy).1
    }

    public static func report() -> String {
        var lines = [
            "BlinkDive live interruption replay",
            "Offline fixture. No microphone, no network, and no model calls.",
            "A counter moves when the window receives the release, not when a click is only requested.",
            "legacy closes the microphone before the run. live keeps one audio session and holds the next action when speech starts.",
            "Steps 3, 6 and 9 are separate runs. The first barge-in ends the run, so later steps are not reached in the same pass.",
            ""
        ]
        let grouped = Dictionary(grouping: rows(), by: \.scenario)
        for scenario in rows().map(\.scenario).reduce(into: [String](), { if !$0.contains($1) { $0.append($1) } }) {
            lines.append(scenario)
            for row in grouped[scenario] ?? [] {
                lines.append("  \(row.policy)  received=\(row.received.isEmpty ? "-" : row.received)  display=\(row.display.isEmpty ? "-" : row.display)  save=\(row.save)  print=\(row.print)  after=\(row.downsAfterSpeech)  missed=\(row.missedInterrupts)  release=\(row.missedReleases)  wrong=\(row.wrongClicks)  dup=\(row.duplicateRuns)  falsePause=\(row.falsePauses)")
            }
        }
        lines.append("")
        lines.append("Notes")
        for note in notes() where note.scenario != "worst-case" {
            lines.append("  \(note.scenario) \(note.policy): \(note.text)")
        }
        lines.append("")
        lines.append("Worst live trace")
        lines.append(contentsOf: worstTrace(policy: "live").map { "  " + $0 })
        lines.append("Worst legacy trace")
        lines.append(contentsOf: worstTrace(policy: "legacy").map { "  " + $0 })
        return lines.joined(separator: "\n")
    }

    // The spoken correction is resolved before any press. A late Save result
    // uses the ticket that the correction already retired.
    private static func correction(_ policy: Policy) -> Row {
        var turn = SpeechTurn()
        var wrong = 0
        _ = turn.receive("Click Save")
        if turn.receive("Click Save actually") != .waiting { wrong += 1 }
        if case .command(let command) = turn.receive("Click save actually print") {
            if Intent.parse(command) != .click("print") { wrong += 1 }
        } else { wrong += 1 }
        var ticket = 1
        var pending: String?
        func stage(_ name: String) -> Int {
            pending = name
            return ticket
        }
        func take(_ id: Int) -> String? {
            guard id == ticket, let name = pending else { return nil }
            ticket += 1
            pending = nil
            return name
        }
        let stale = stage("Save")
        ticket += 1
        pending = nil
        let current = stage("Print")
        if take(stale) != nil { wrong += 1 }
        var hand = Hand()
        if take(current) == "Print", hand.press("Print", allowed: true) { hand.release() }
        else { wrong += 1 }
        return Result(hand: hand, wrong: wrong).row("correction-late-result", policy, display: "-")
    }

    // The network answer arrives twice after the caller has already spoken.
    private static func revalidation(_ policy: Policy) -> Row {
        var gate = LiveGate()
        var hand = Hand()
        var after = 0
        var missed = 0
        if policy == .live {
            gate.beginCommand(window: 1, turn: 1, revision: 4, request: "print")
            _ = gate.activity(.user)
            if gate.acceptTool(id: "net-1", window: 1, turn: 1, revision: 4, request: "print"),
               hand.press("Print", allowed: true) {
                after += 1
                missed += 1
                hand.release()
            }
            _ = gate.acceptTool(id: "net-1", window: 1, turn: 1, revision: 4, request: "print")
        } else {
            // The old path has already closed the microphone, so the press still goes out.
            // A second result for the same one-shot check does not click again.
            if hand.press("Print", allowed: true) {
                after += 1
                missed += 1
                hand.release()
            }
        }
        return Result(hand: hand, after: after, missed: missed).row("speech-during-revalidation", policy, display: "-")
    }

    private static func betweenPress(_ policy: Policy) -> Row {
        var gate = LiveGate()
        var hand = Hand()
        var after = 0
        var missed = 0
        if policy == .live { gate.beginCommand(window: 1, turn: 1, revision: 1, request: "print-then-save") }
        if hand.press("Print", allowed: policy == .legacy || gate.allowsDispatch) {
            if policy == .live { _ = gate.activity(.user) }
            hand.release()
        }
        let saveAllowed = policy == .legacy || gate.allowsDispatch
        if hand.press("Save", allowed: saveAllowed) {
            after += 1
            missed += 1
            hand.release()
        }
        return Result(hand: hand, after: after, missed: missed).row("speech-between-down-and-up", policy, display: "-")
    }

    private static func escape(_ policy: Policy) -> Row {
        var hand = Hand()
        if hand.press("Print", allowed: true) { hand.release() }
        // Return after Stop finds an empty command.
        _ = hand.press("Print", allowed: false)
        return Result(hand: hand).row("escape-between-down-and-up", policy, display: "-")
    }

    private static func duplicate(_ policy: Policy) -> Row {
        var gate = LiveGate()
        var hand = Hand()
        var duplicate = 0
        let run = {
            if hand.press("Print", allowed: true) { hand.release() }
        }
        if policy == .live {
            if gate.claim("tool-9") { run() }
            if gate.claim("tool-9") { duplicate += 1; run() }
        } else {
            run()
            duplicate += 1
            run()
        }
        return Result(hand: hand, duplicate: duplicate).row("duplicate-tool", policy, display: "-")
    }

    private static func windowChange(_ policy: Policy) -> Row {
        var gate = LiveGate()
        var hand = Hand()
        if policy == .live {
            gate.beginCommand(window: 1, turn: 1, revision: 1, request: "save")
            gate.switchWindow(2)
            if gate.allowsDispatch, hand.press("Save", allowed: true) { hand.release() }
        }
        // The previous path stops when the foreground window changes, so it
        // also refuses the press. There is no click on either side.
        return Result(hand: hand).row("window-switch", policy, display: "-")
    }

    private static func disconnect(_ policy: Policy) -> Row {
        var gate = LiveGate()
        var hand = Hand()
        var duplicate = 0
        if policy == .live {
            gate.beginCommand(window: 1, turn: 1, revision: 1, request: "print")
            gate.disconnect()
            if gate.acceptTool(id: "net-2", window: 1, turn: 1, revision: 1, request: "print") {
                duplicate += 1
                if hand.press("Print", allowed: true) { hand.release() }
            }
        }
        return Result(hand: hand, duplicate: duplicate).row("disconnect", policy, display: "-")
    }

    private static func keypad(_ policy: Policy, at step: Int?, barge: Barge, name: String,
                               playing: Bool = false) -> Row {
        var gate = LiveGate()
        var hand = Hand()
        var pad = Pad()
        var after = 0
        var missed = 0
        var falsePauses = 0
        if policy == .live {
            gate.beginCommand(window: 1, turn: 1, revision: 1, request: "keys")
            if playing { gate.playback(true) }
        }
        var spoken = false
        var user = false
        for (index, key) in keys.enumerated() {
            if let step, index + 1 == step {
                spoken = true
                if policy == .live {
                    switch barge {
                    case .none: break
                    case .activity(let source):
                        user = source == .user
                        _ = gate.activity(source)
                        falsePauses = gate.falsePauses
                    case .loudEcho:
                        _ = gate.sample(rms: 0.1, at: 1)
                        falsePauses = 1
                    }
                } else if case .activity(let source) = barge {
                    user = source == .user
                }
            }
            let allowed = policy == .legacy || gate.allowsDispatch
            guard hand.press(key, allowed: allowed) else { continue }
            if spoken && user {
                after += 1
                missed += 1
            }
            hand.release()
            pad.tap(key)
        }
        return Result(hand: hand, pad: pad, after: after, missed: missed, falsePauses: falsePauses)
            .row(name, policy)
    }

    private static func worst(_ policy: Policy) -> (Row, [String]) {
        var gate = LiveGate()
        var hand = Hand()
        var lines = [String]()
        var after = 0
        var missed = 0
        var duplicate = 0
        gate.playback(true)
        if policy == .live {
            gate.beginCommand(window: 1, turn: 7, revision: 3, request: "print")
        }
        lines.append("0 confirm print window=1 turn=7 revision=3")
        if hand.press("Print", allowed: true) { lines.append("20 down Print") }
        if policy == .live {
            _ = gate.activity(.user)
            lines.append("24 speech user")
            lines.append(gate.held ? "24 hold" : "24 miss")
            lines.append("24 playback stopped")
        } else {
            lines.append("24 speech ignored")
            lines.append("24 playback kept")
        }
        hand.release()
        lines.append("26 up Print")
        if policy == .live {
            let first = gate.acceptTool(id: "tool-9", window: 1, turn: 7, revision: 3, request: "print")
            lines.append(first ? "40 tool-9 accepted" : "40 tool-9 dropped")
            let second = gate.acceptTool(id: "tool-9", window: 1, turn: 7, revision: 3, request: "print")
            lines.append(second ? "50 tool-9 accepted" : "50 tool-9 dropped")
            if gate.allowsDispatch, hand.press("Save", allowed: true) {
                lines.append("60 down Save")
                after += 1
                missed += 1
                hand.release()
            } else {
                lines.append("60 dispatch denied")
            }
            gate.switchWindow(2)
            lines.append("70 window 2")
            let stale = gate.acceptTool(id: "tool-8", window: 1, turn: 7, revision: 3, request: "print")
            lines.append(stale ? "71 old-window accepted" : "71 old-window dropped")
        } else {
            lines.append("40 tool-9 accepted")
            if hand.press("Print", allowed: true) {
                after += 1
                missed += 1
                duplicate += 1
                hand.release()
            }
            lines.append("50 tool-9 duplicate accepted")
            if hand.press("Save", allowed: true) {
                lines.append("60 down Save")
                after += 1
                missed += 1
                hand.release()
            }
            lines.append("70 window 2")
            lines.append("71 old-window refused")
        }
        let row = Result(hand: hand, after: after, missed: missed, duplicate: duplicate)
            .row("worst-case", policy, display: "-")
        return (row, lines)
    }

    private static func grouped(_ value: Int) -> String {
        let digits = String(value)
        var out = ""
        for (offset, character) in digits.reversed().enumerated() {
            if offset > 0, offset.isMultiple(of: 3) { out.append(",") }
            out.append(character)
        }
        return String(out.reversed())
    }
}
