import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

public struct Window: Equatable, Sendable {
    public let pid: Int32
    public let id: UInt32
    public let bounds: CGRect

    public init(pid: Int32, id: UInt32, bounds: CGRect) {
        self.pid = pid
        self.id = id
        self.bounds = bounds
    }

    /// ScreenCaptureKit can add a small badge inside the window's top left corner.
    /// Geometry alone is insufficient. The caller also verifies order and AX focus.
    public func resemblesCaptureBadge(on target: Window) -> Bool {
        pid == target.pid && id != target.id && target.bounds.contains(bounds) &&
            bounds.minX - target.bounds.minX <= 16 && bounds.minY - target.bounds.minY <= 16 &&
            (40...120).contains(bounds.width) && (16...32).contains(bounds.height)
    }
}

public enum KeyboardKey: String, Equatable, Sendable {
    case `return`
    case escape
    case tab
    case space
    case up
    case down
    case left
    case right

    public var title: String {
        switch self {
        case .return: return "Return"
        case .escape: return "Escape"
        case .tab: return "Tab"
        case .space: return "Space"
        case .up: return "Up Arrow"
        case .down: return "Down Arrow"
        case .left: return "Left Arrow"
        case .right: return "Right Arrow"
        }
    }
}

public enum KeyboardShortcut: String, Equatable, Sendable {
    case commandSpace = "command_space"
    case commandA = "command_a"
    case commandC = "command_c"
    case commandV = "command_v"
    case commandX = "command_x"
    case commandZ = "command_z"
    case commandShiftZ = "command_shift_z"
    case commandF = "command_f"
    case commandS = "command_s"
    case commandN = "command_n"
    case commandO = "command_o"
    case commandT = "command_t"
    case commandR = "command_r"
    case commandLeftBracket = "command_left_bracket"
    case commandRightBracket = "command_right_bracket"
    case commandEqual = "command_equal"
    case commandMinus = "command_minus"
    case controlTab = "control_tab"
    case controlShiftTab = "control_shift_tab"

    public var title: String {
        switch self {
        case .commandSpace: return "Command Space"
        case .commandA: return "Command A"
        case .commandC: return "Command C"
        case .commandV: return "Command V"
        case .commandX: return "Command X"
        case .commandZ: return "Command Z"
        case .commandShiftZ: return "Command Shift Z"
        case .commandF: return "Command F"
        case .commandS: return "Command S"
        case .commandN: return "Command N"
        case .commandO: return "Command O"
        case .commandT: return "Command T"
        case .commandR: return "Command R"
        case .commandLeftBracket: return "Command ["
        case .commandRightBracket: return "Command ]"
        case .commandEqual: return "Command ="
        case .commandMinus: return "Command -"
        case .controlTab: return "Control Tab"
        case .controlShiftTab: return "Control Shift Tab"
        }
    }

    public var usesShift: Bool { self == .commandShiftZ || self == .controlShiftTab }
    public var usesControl: Bool { self == .controlTab || self == .controlShiftTab }
    public var usesCommand: Bool { !usesControl }
}

public enum BrowserCommand: String, Equatable, Sendable {
    case back
    case forward
    case reload
    case newTab
    case zoomIn
    case zoomOut
    case find
    case nextTab
    case previousTab

    public var shortcut: KeyboardShortcut {
        switch self {
        case .back: return .commandLeftBracket
        case .forward: return .commandRightBracket
        case .reload: return .commandR
        case .newTab: return .commandT
        case .zoomIn: return .commandEqual
        case .zoomOut: return .commandMinus
        case .find: return .commandF
        case .nextTab: return .controlTab
        case .previousTab: return .controlShiftTab
        }
    }
}

public enum BrowserMatch {
    private static let exact: Set<String> = [
        "arc", "brave browser", "chrome", "chromium", "duckduckgo", "edge", "firefox",
        "librewolf", "msedge", "opera", "orion", "safari", "safari technology preview", "vivaldi", "zen", "zen browser"
    ]
    private static let families = [
        "google chrome", "microsoft edge", "mozilla firefox", "firefox",
        "brave browser", "brave", "opera", "chromium"
    ]

    public static func isBrowser(_ applicationName: String?) -> Bool {
        guard let applicationName else { return false }
        let name = applicationName.replacingOccurrences(of: ".app", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return exact.contains(name) || families.contains(where: { name == $0 || name.hasPrefix($0 + " ") })
    }
}

public enum ScrollAmount: Equatable, Sendable {
    case lines(Int)
    case pages(Double)

    public func lines(in window: Window) -> Int {
        switch self {
        case .lines(let count): return max(1, min(10, count))
        case .pages(let count):
            let lines = Int((abs(count) * window.bounds.height * 0.85 / 40).rounded())
            return max(1, min(60, lines))
        }
    }
}

public enum PointClickKind: String, Equatable, Sendable {
    case single
    case double
    case secondary

    public var verb: String {
        switch self {
        case .single: return "Click"
        case .double: return "Double-click"
        case .secondary: return "Secondary-click"
        }
    }
}

public enum Action: Equatable, Sendable {
    case click(Label)
    case scroll(up: Bool, lines: Int)
    case type(String)
    case typeIn(Label, String, submit: Bool)
    case key(KeyboardKey)
    case shortcut(KeyboardShortcut)
    case openApplication(String)
    case openAddress(String)
    case clickPoint(x: Int, y: Int, target: String?, kind: PointClickKind)
    case drag(fromX: Int, fromY: Int, toX: Int, toY: Int, target: String?)

    public var description: String {
        switch self {
        case .click(let label): return "Click “\(label.text)”"
        case .scroll(let up, _): return up ? "Scroll up" : "Scroll down"
        case .type(let value): return "Type “\(value)”"
        case .typeIn(let label, let value, let submit):
            return "Type “\(value)” in “\(label.text)”" + (submit ? " and press Return" : "")
        case .key(let key): return "Press \(key.title)"
        case .shortcut(let shortcut): return "Press \(shortcut.title)"
        case .openApplication(let name): return "Open \(name)"
        case .openAddress(let address): return "Open \(address)"
        case .clickPoint(_, _, let target, let kind):
            if let target { return "\(kind.verb) visual target “\(target)”" }
            return "\(kind.verb) the highlighted point"
        case .drag(_, _, _, _, let target):
            if let target { return "Drag visual target “\(target)”" }
            return "Drag along the highlighted path"
        }
    }
}

/// Owned by the main actor. Async vision and speech results must carry their ticket.
public struct Control {
    public private(set) var ticket = 0
    public private(set) var pending: Action?
    private var window: Window?
    private var localGoal: String?
    private var modelGoal: String?
    private var deadline: TimeInterval = 0

    public init() {}

    @discardableResult
    public mutating func interrupt() -> Int {
        ticket += 1
        pending = nil
        window = nil
        localGoal = nil
        modelGoal = nil
        return ticket
    }

    @discardableResult
    public mutating func stage(_ action: Action, in window: Window, ticket: Int, now: TimeInterval,
                               localGoal: String? = nil, modelGoal: String? = nil) -> Bool {
        guard ticket == self.ticket, pending == nil else {
            if CommandLine.arguments.contains("--timings") {
                print("BlinkDive,event,control_stage_reject,\(ticket)v\(self.ticket)\(pending == nil ? "x" : "PENDING")")
                fflush(stdout)
            }
            return false
        }
        pending = action
        self.window = window
        self.localGoal = localGoal
        self.modelGoal = modelGoal
        deadline = now + 12
        return true
    }

    /// One shot even when validation fails. A late callback must never consume a newer proposal.
    public mutating func take(ticket: Int, in current: Window, labels: [Label], now: TimeInterval,
                              buttonSequence: ButtonSequence? = nil) -> Action? {
        guard self.ticket == ticket, let action = pending else { return nil }
        defer { interrupt() }
        guard current == window, now <= deadline else { return nil }
        if case .click(let old) = action {
            let match: LabelIndex.Match
            if let buttonSequence {
                guard buttonSequence.buttons.first == old, localGoal == nil, modelGoal == nil else { return nil }
                match = ButtonSequence.match(old.text, in: labels)
            } else {
                match = localGoal.map { LocalGoal.resolve($0, in: labels) }
                    ?? LabelIndex(labels).match(old.text, allowSubstring: false)
            }
            guard case .found(let fresh) = match, normalize(old.text) == normalize(fresh.text),
                  old.sameLocation(as: fresh), old.isChecked == fresh.isChecked,
                  !fresh.hasCompetingControl(in: labels)
            else { return nil }
            if let modelGoal, !Planner.supportsTarget(fresh, goal: modelGoal, in: labels) { return nil }
            return .click(fresh)
        }
        if case .typeIn(let old, let text, let submit) = action {
            let match = LabelIndex(labels).match(old.text, allowSubstring: false)
            guard case .found(let fresh) = match, normalize(old.text) == normalize(fresh.text),
                  old.sameLocation(as: fresh), old.isChecked == fresh.isChecked,
                  !fresh.hasCompetingControl(in: labels), fresh.isEditableTarget
            else { return nil }
            return .typeIn(fresh, text, submit: submit)
        }
        return action
    }
}
