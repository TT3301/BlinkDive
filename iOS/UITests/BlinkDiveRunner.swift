import XCTest
import BlinkDiveMobileCore

/// The physical runner has exactly one test. It takes a one-use channel from
/// the test session and asks the foreground app for the approved order.
#if !targetEnvironment(simulator)
final class BlinkDiveDeviceSession: XCTestCase {
    @MainActor
    func testReviewedOrder() throws {
        let raw = try XCTUnwrap(ProcessInfo.processInfo.environment["BLINK_CHANNEL"])
        try PhoneRunner.perform(try XCTUnwrap(DeviceTicket(raw)))
    }
}
#endif

@MainActor
enum PhoneRunner {
    private struct Halt: Error {
        let reason: String
        init(_ reason: String) { self.reason = reason }
    }

    static func perform(_ ticket: DeviceTicket, capture: ((String) -> Void)? = nil) throws {
        let link = try RunnerChannel(ticket: ticket)
        let order = link.order, plan = order.plan
        let home = XCUIApplication(bundleIdentifier: order.owner)
        let target = XCUIApplication(bundleIdentifier: plan.steps[0].value)
        var count = 0
        var label = "", value = ""
        var fault: String?
        do {
            guard order.owner != plan.steps[0].value else { throw Halt("target") }
            for (index, step) in plan.steps.enumerated() {
                try link.authorize(index)
                if index > 0 { try requireTarget(target) }
                switch step.kind {
                case .launch:
                    if step.value == "com.apple.Preferences" { target.launch() }
                    else { target.activate() }
                    guard target.wait(for: .runningForeground, timeout: 6) else { throw Halt("target") }
                    try requireTarget(target)
                case .tap, .scroll_to:
                    let terms = plan.alternatives(step.value)
                    let scrolls = step.kind == .scroll_to ? 5 : (plan.steps[0].value == "com.apple.Preferences" ? 2 : 0)
                    let control = try locate(target, terms: terms, scrolls: scrolls)
                    if step.kind == .tap {
                        try requireTarget(target)
                        guard !sensitive(control.label), control.isEnabled, control.isHittable else { throw Halt("blocked") }
                        control.tap()
                    }
                case .type:
                    guard let field = step.field, !sensitive(field) else { throw Halt("blocked") }
                    let control = try locate(target, terms: [field], scrolls: 0, editing: true)
                    guard !sensitive(control.label), control.isEnabled else { throw Halt("blocked") }
                    try requireTarget(target)
                    control.tap()
                    try requireTarget(target)
                    guard control.exists, control.isHittable, target.secureTextFields.count == 0 else { throw Halt("blocked") }
                    control.typeText(step.value)
                }
                count += 1
            }
            try requireTarget(target)
            capture?("External")
            (label, value) = try read(target, plan: plan)
        } catch let stop as Halt {
            #if targetEnvironment(simulator)
            capture?("Stopped-\(count)-" + stop.reason)
            if capture != nil { print(target.debugDescription.prefix(7500)) }
            #endif
            fault = stop.reason
        } catch {
            // Cancellation or loss of the owner stops the sequence immediately.
            return
        }
        home.activate()
        let returned = home.wait(for: .runningForeground, timeout: 7)
        try link.finish(DeviceReceipt(count: count, label: label, value: value, returned: returned, fault: fault))
    }

    private static func requireTarget(_ app: XCUIApplication) throws {
        guard app.state == .runningForeground else { throw Halt("target") }
        guard !app.alerts.firstMatch.exists, !XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists
        else { throw Halt("blocked") }
    }

    private static func sensitive(_ text: String) -> Bool {
        let words = ["passcode", "password", "verification code", "delete", "erase", "payment", "pay now",
                     "send", "purchase", "allow", "transfer", "install profile", "密码", "密碼", "验证码", "驗證碼",
                     "支付", "购买", "購買", "删除", "刪除", "抹掉", "转账", "轉帳", "发送", "傳送", "允许", "允許"]
        return words.contains { text.localizedCaseInsensitiveContains($0) }
    }

    // XCTest waits poll on a timer. Reuse an immediate query result when the
    // current screen already contains the requested elements. Never cache it
    // across interactions, and keep the bounded fallback for slow transitions.
    private static func resolve(_ query: XCUIElementQuery, timeout: TimeInterval) -> [XCUIElement] {
        let current = query.allElementsBoundByIndex
        if !current.isEmpty { return current }
        guard query.firstMatch.waitForExistence(timeout: timeout) else { return [] }
        return query.allElementsBoundByIndex
    }

    private static func locate(_ app: XCUIApplication, terms: [String], scrolls: Int, editing: Bool = false) throws -> XCUIElement {
        let test = NSPredicate(format: "label IN %@ OR identifier IN %@", terms, terms)
        let kinds: [XCUIElement.ElementType] = editing ? [.textField, .searchField, .textView] :
            [.button, .cell, .staticText, .link, .switch, .image, .other]
        for attempt in 0...scrolls {
            let query = app.descendants(matching: .any).matching(test)
            let candidates = resolve(query, timeout: attempt == 0 ? 1.6 : 0.5)
                .filter { kinds.contains($0.elementType) && $0.isHittable }
            if let first = candidates.first {
                if candidates.count == 1 { return first }
                let rect = first.frame
                guard candidates.dropFirst().allSatisfy({ rect.contains($0.frame) || $0.frame.contains(rect) }) else {
                    throw Halt("ambiguous")
                }
                return first
            }
            if attempt < scrolls { try requireTarget(app); app.swipeUp() }
        }
        throw Halt("missing")
    }

    private static func read(_ app: XCUIApplication, plan: PhonePlan) throws -> (String, String) {
        let labels = plan.alternatives(plan.expected)
        guard !sensitive(plan.expected) else { throw Halt("blocked") }
        let tests = labels.map { NSPredicate(format: "label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                                             $0, $0 + ", ", $0 + "，") }
        let matches = app.descendants(matching: .any).matching(NSCompoundPredicate(orPredicateWithSubpredicates: tests))
        for element in resolve(matches, timeout: 3) {
            guard element.elementType != .secureTextField, element.isHittable else { continue }
            let text = element.label
            guard let name = labels.first(where: { text == $0 || text.hasPrefix($0 + ", ") ||
                text.hasPrefix($0 + "，") }) else { continue }
            let tail = String(text.dropFirst(name.count)).trimmingCharacters(in: CharacterSet(charactersIn: "，, "))
            var fieldValue = ""
            if plan.steps[0].value == "com.apple.Preferences" {
                fieldValue = tail.isEmpty ? (element.value as? String ?? "") : tail
                if fieldValue.isEmpty, labels.contains("iOS Version") || labels.contains("Model Name") {
                    let rect = element.frame
                    let adjacent = app.staticTexts.allElementsBoundByIndex.filter {
                        let other = $0.frame
                        return abs(other.midY - rect.midY) < 9 && other.minX > rect.midX && !labels.contains($0.label)
                    }
                    if adjacent.count == 1 { fieldValue = adjacent[0].label }
                }
            }
            let value = String(fieldValue.prefix(180))
            if DeviceReceipt(count: plan.steps.count, label: name, value: value, returned: true).verifies(plan) {
                return (name, value)
            }
        }
        throw Halt("proof")
    }
}
