import XCTest
import UIKit
import Vision
import ObjectiveC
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

    static func perform(_ ticket: DeviceTicket, capture: ((String) -> Void)? = nil,
                        completed: ((LiveNavigation.Destination) -> Void)? = nil) throws {
        let link = try RunnerChannel(ticket: ticket)
        repeat {
            let ok = try run(link, capture: capture)
            guard ok, let live = link.order.live else { return }
            completed?(live.destination)
            do { try link.nextLiveOrder() } catch { return }
        } while true
    }

    private struct Located {
        let element: XCUIElement
        let label: String
        let frame: CGRect
        let enabled: Bool
        var focused: Bool = false
    }

    private static func run(_ link: RunnerChannel, capture: ((String) -> Void)?) throws -> Bool {
        let order = link.order, plan = order.plan
        let home = XCUIApplication(bundleIdentifier: order.owner)
        let target = XCUIApplication(bundleIdentifier: plan.steps[0].value)
        var count = 0
        var stepMilliseconds = [Int]()
        var depth = 0
        var label = "", value = ""
        var fault: String?
        do {
            guard order.owner != plan.steps[0].value else { throw Halt("target") }
            for (index, step) in plan.steps.enumerated() {
                let started = ProcessInfo.processInfo.systemUptime
                try link.authorize(index)
                // Read-only lookup may happen on a transitional page. Every
                // mutation below performs its own fresh target/alert check, so
                // a duplicate check here only adds automation round trips.
                switch step.kind {
                case .launch:
                    if let live = order.live {
                        depth = try open(live, target)
                    } else if step.value == "com.apple.Preferences" {
                        _ = try settingsPage(target, goal: 0)
                    } else { target.activate() }
                    guard target.wait(for: .runningForeground, timeout: 6) else { throw Halt("target") }
                    try requireTarget(target)
                case .tap, .scroll_to:
                    // A follow-up may start on General or About. Only skip
                    // navigation proven by the current front page.
                    if order.live != nil, index <= depth { break }
                    let terms = plan.alternatives(step.value)
                    let scrolls = step.kind == .scroll_to ? 5 : (plan.steps[0].value == "com.apple.Preferences" ? 2 : 0)
                    let control = try locate(target, terms: terms, scrolls: scrolls)
                    if step.kind == .tap {
                        try requireTarget(target)
                        guard !sensitive(control.label), control.enabled else { throw Halt("blocked") }
                        tapLocated(control)
                    }
                case .tap_at:
                    guard let x = step.x, let y = step.y, !sensitive(step.value) else { throw Halt("blocked") }
                    try requireTarget(target)
                    guard target.secureTextFields.count == 0,
                          coordinateEvidence(in: target, label: step.value, x: x, y: y) else { throw Halt("missing") }
                    let point = try normalizedCoordinate(in: target, x: x, y: y)
                    try requireTarget(target)
                    if !fastTap(at: point.screenPoint) {
                        point.tap()
                    }
                case .type:
                    guard let field = step.field, !sensitive(field) else { throw Halt("blocked") }
                    let typeStart = ProcessInfo.processInfo.systemUptime
                    let control = try locate(target, terms: [field], scrolls: 0, editing: true)
                    guard !sensitive(control.label), control.enabled else { throw Halt("blocked") }
                    try requireTarget(target)
                    tapLocated(control)
                    let tapEnd = ProcessInfo.processInfo.systemUptime
                    try requireTarget(target)
                    // The tap can make the keyboard or search UI re-render the
                    // field, so the pre-tap element reference is not proof of
                    // focus. Locate the approved field again and require focus
                    // before synthesizing text.
                    let focused = try locate(target, terms: [field], scrolls: 0, editing: true, needsHittable: false)
                    let relocateEnd = ProcessInfo.processInfo.systemUptime
                    let focusNow = focused.focused
                    let focusEnd = ProcessInfo.processInfo.systemUptime
                    let keyboardVisible = focusNow || target.keyboards.firstMatch.exists ||
                        XCUIApplication(bundleIdentifier: "com.apple.springboard").keyboards.firstMatch.exists
                    let keyboardEnd = ProcessInfo.processInfo.systemUptime
                    guard focused.enabled, focusNow || keyboardVisible,
                          target.secureTextFields.count == 0 else { throw Halt("blocked") }
                    let secureEnd = ProcessInfo.processInfo.systemUptime
                    if !fastType(step.value) {
                        focused.element.typeText(step.value)
                    }
                    #if targetEnvironment(simulator)
                    func ms(_ t: TimeInterval, _ since: TimeInterval) -> Int { Int((t - since) * 1000) }
                    let end = ProcessInfo.processInfo.systemUptime
                    print("Type step breakdown ms tap=\(ms(tapEnd, typeStart)) relocate=\(ms(relocateEnd, tapEnd)) focus=\(ms(focusEnd, relocateEnd)) keyboard=\(ms(keyboardEnd, focusEnd)) secure=\(ms(secureEnd, keyboardEnd)) type=\(ms(end, secureEnd))")
                    #endif
                case .swipe:
                    try requireTarget(target)
                    switch step.value {
                    case "up": if !fastSwipe(in: target, direction: "up") { target.swipeUp() }
                    case "down": if !fastSwipe(in: target, direction: "down") { target.swipeDown() }
                    case "left": if !fastSwipe(in: target, direction: "left") { target.swipeLeft() }
                    case "right": if !fastSwipe(in: target, direction: "right") { target.swipeRight() }
                    default: throw Halt("missing")
                    }
                case .wait:
                    guard let milliseconds = Int(step.value), (100...5000).contains(milliseconds) else { throw Halt("blocked") }
                    Thread.sleep(forTimeInterval: Double(milliseconds) / 1000)
                }
                count += 1
                stepMilliseconds.append(max(0, Int((ProcessInfo.processInfo.systemUptime - started) * 1000)))
            }
            try requireTarget(target)
            if order.live == nil { capture?("External") }
            if (order.live != nil && order.live?.destination.settingsDepth == nil) ||
                (order.live == nil && plan.steps.count == 1 && plan.steps[0].kind == .launch) {
                // Launch-only proof is the verified foreground application
                // itself; there need not be a label with the app's name on
                // the destination page.
                label = plan.expected
            } else {
                (label, value) = try read(target, plan: plan)
            }
        } catch let stop as Halt {
            #if targetEnvironment(simulator)
            if order.live == nil {
                capture?("Stopped-\(count)-" + stop.reason)
            } else {
                print("Live stopped after \(count) steps: " + stop.reason)
            }
            #endif
            fault = stop.reason
        } catch {
            // Cancellation or loss of the owner stops the sequence immediately.
            return false
        }
        var returned = false
        if order.live == nil {
            home.activate()
            returned = home.wait(for: .runningForeground, timeout: 7)
        }
        #if targetEnvironment(simulator)
        print("Phone step timings ms: " + stepMilliseconds.map(String.init).joined(separator: ","))
        #endif
        try link.finish(DeviceReceipt(count: count, label: label, value: value, returned: returned,
                                      fault: fault, scene: fault == nil ? nil : scene(target),
                                      stepMilliseconds: stepMilliseconds))
        return fault == nil
    }

    private static func open(_ live: LiveNavigation, _ target: XCUIApplication) throws -> Int {
        let goal = live.destination.settingsDepth
        if live.launch != .direct {
            let app: LiveNavigation.Destination = goal == nil ? live.destination : .settings
            try launchFromHome(app, via: live.launch, target: target)
            if goal == nil { return 0 }
        }
        guard let goal else { target.activate(); return 0 }
        return try settingsPage(target, goal: goal)
    }

    /// Synthesize only the text-input event after the owner-approved field has
    /// been focused and checked. Public typeText remains the fallback and is
    /// always used if XCTest's private event primitives are unavailable.
    private static func fastType(_ text: String) -> Bool {
        guard !text.isEmpty,
              let recordClass = NSClassFromString("XCSynthesizedEventRecord"),
              let pathClass = NSClassFromString("XCPointerEventPath"),
              let symbol = dlsym(dlopen(nil, RTLD_LAZY), "objc_msgSend") else { return false }
        let allocSel = NSSelectorFromString("alloc")
        let initRecordSel = NSSelectorFromString("initWithName:")
        let initPathSel = NSSelectorFromString("initForTextInput")
        let typeSel = NSSelectorFromString("typeText:atOffset:typingSpeed:shouldRedact:")
        let addSel = NSSelectorFromString("addPointerEventPath:")
        let synthesizeSel = NSSelectorFromString("synthesizeWithError:")
        guard class_respondsToSelector(recordClass, initRecordSel),
              class_respondsToSelector(recordClass, addSel),
              class_respondsToSelector(recordClass, synthesizeSel),
              class_respondsToSelector(pathClass, initPathSel),
              class_respondsToSelector(pathClass, typeSel) else { return false }

        typealias AllocSend = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        typealias RecordInitSend = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
        typealias PathInitSend = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        typealias TypeTextSend = @convention(c) (AnyObject, Selector, NSString, Double, UInt, Bool) -> Void
        typealias VoidObjectSend = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        typealias SynthesizeSend = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<AnyObject?>?) -> Bool
        let allocSend = unsafeBitCast(symbol, to: AllocSend.self)
        let recordInit = unsafeBitCast(symbol, to: RecordInitSend.self)
        let pathInit = unsafeBitCast(symbol, to: PathInitSend.self)
        let typeSend = unsafeBitCast(symbol, to: TypeTextSend.self)
        let addSend = unsafeBitCast(symbol, to: VoidObjectSend.self)
        let synthesizeSend = unsafeBitCast(symbol, to: SynthesizeSend.self)

        guard let recordAlloc = allocSend(recordClass, allocSel),
              let pathAlloc = allocSend(pathClass, allocSel),
              let recordRef = recordInit(recordAlloc.takeUnretainedValue(), initRecordSel,
                                         "BlinkDive reviewed text" as NSString),
              let pathRef = pathInit(pathAlloc.takeUnretainedValue(), initPathSel) else { return false }
        let record = recordRef.takeRetainedValue()
        let path = pathRef.takeRetainedValue()
        // XCTest's default is sixty characters per second. Keep that proven
        // input cadence; the saving here comes from avoiding idle waits, not
        // from emitting physically implausible keyboard events.
        typeSend(path, typeSel, text as NSString, 0, 60, false)
        addSend(record, addSel, path)
        var failure: AnyObject?
        return withUnsafeMutablePointer(to: &failure) { error in
            synthesizeSend(record, synthesizeSel, error)
        }
    }

    /// Synthesize a touch drag along a straight path. Unlike a flick, slow
    /// drags are how iOS recognizes pull-down gestures such as Spotlight.
    static func fastDrag(in app: XCUIApplication, from start: CGPoint, to end: CGPoint, duration: Double, name: String = "BlinkDive reviewed drag") -> Bool {
        return synthesizeDrag(in: app, from: start, to: end, duration: duration, name: name)
    }

    /// Rebuild XCTest's default 1000 pt/s swipe as a touch event path. The
    /// geometry matches XCTest: start opposite the gesture direction, travel
    /// at most 200 points across the screen center, then lift immediately.
    static func fastSwipe(in app: XCUIApplication, direction: String) -> Bool {
        let bounds = screenBounds(app)
        let horizontal = direction == "left" || direction == "right"
        let travel = min((horizontal ? bounds.size.width : bounds.size.height) - 10, 200)
        guard travel >= 40 else { return false }
        let half = travel / 2
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let start: CGPoint
        let end: CGPoint
        switch direction {
        case "up":
            start = CGPoint(x: center.x, y: center.y + half); end = CGPoint(x: center.x, y: center.y - half)
        case "down":
            start = CGPoint(x: center.x, y: center.y - half); end = CGPoint(x: center.x, y: center.y + half)
        case "left":
            start = CGPoint(x: center.x + half, y: center.y); end = CGPoint(x: center.x - half, y: center.y)
        case "right":
            start = CGPoint(x: center.x - half, y: center.y); end = CGPoint(x: center.x + half, y: center.y)
        default:
            return false
        }
        return synthesizeDrag(in: app, from: start, to: end, duration: travel / 1000, name: "BlinkDive reviewed swipe")
    }

    private static func synthesizeDrag(in app: XCUIApplication, from start: CGPoint, to end: CGPoint, duration: Double, name: String) -> Bool {
        guard let recordClass = NSClassFromString("XCSynthesizedEventRecord"),
              let pathClass = NSClassFromString("XCPointerEventPath"),
              let symbol = dlsym(dlopen(nil, RTLD_LAZY), "objc_msgSend") else { return false }
        let allocSel = NSSelectorFromString("alloc")
        let initRecordSel = NSSelectorFromString("initWithName:displayID:interfaceOrientation:")
        let initPathSel = NSSelectorFromString("initForTouchAtPoint:offset:")
        let moveSel = NSSelectorFromString("moveToPoint:atOffset:")
        let liftSel = NSSelectorFromString("liftUpAtOffset:")
        let addSel = NSSelectorFromString("addPointerEventPath:")
        let offsetSel = NSSelectorFromString("setOriginalOffset:")
        let synthesizeSel = NSSelectorFromString("synthesizeWithError:")
        guard class_respondsToSelector(recordClass, initRecordSel),
              class_respondsToSelector(recordClass, addSel),
              class_respondsToSelector(recordClass, offsetSel),
              class_respondsToSelector(recordClass, synthesizeSel),
              class_respondsToSelector(pathClass, initPathSel),
              class_respondsToSelector(pathClass, moveSel),
              class_respondsToSelector(pathClass, liftSel) else { return false }

        typealias AllocSend = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        typealias RecordInitSend = @convention(c) (AnyObject, Selector, NSString, UInt64, Int) -> Unmanaged<AnyObject>?
        typealias PathInitSend = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Unmanaged<AnyObject>?
        typealias MoveSend = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias VoidDoubleSend = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias VoidObjectSend = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        typealias VoidVectorSend = @convention(c) (AnyObject, Selector, CGVector) -> Void
        typealias SynthesizeSend = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<AnyObject?>?) -> Bool
        let allocSend = unsafeBitCast(symbol, to: AllocSend.self)
        let recordInit = unsafeBitCast(symbol, to: RecordInitSend.self)
        let pathInit = unsafeBitCast(symbol, to: PathInitSend.self)
        let moveSend = unsafeBitCast(symbol, to: MoveSend.self)
        let liftSend = unsafeBitCast(symbol, to: VoidDoubleSend.self)
        let addSend = unsafeBitCast(symbol, to: VoidObjectSend.self)
        let offsetSend = unsafeBitCast(symbol, to: VoidVectorSend.self)
        let synthesizeSend = unsafeBitCast(symbol, to: SynthesizeSend.self)

        guard let recordAlloc = allocSend(recordClass, allocSel),
              let pathAlloc = allocSend(pathClass, allocSel) else { return false }
        if displayCache == nil {
            displayCache = (XCUIScreen.main.value(forKey: "displayID") as? NSNumber)?.uint64Value ?? 0
        }
        let now = ProcessInfo.processInfo.systemUptime
        let orientation: Int
        if let cached = orientationCache, now - cached.at < 1 {
            orientation = cached.value
        } else {
            orientation = max(1, XCUIDevice.shared.orientation.rawValue)
            orientationCache = (orientation, now)
        }
        guard let recordRef = recordInit(recordAlloc.takeUnretainedValue(), initRecordSel,
                                         name as NSString,
                                         displayCache ?? 0, orientation),
              let pathRef = pathInit(pathAlloc.takeUnretainedValue(), initPathSel, start, 0) else { return false }
        let record = recordRef.takeRetainedValue()
        let path = pathRef.takeRetainedValue()
        moveSend(path, moveSel, end, duration)
        liftSend(path, liftSel, duration)
        addSend(record, addSel, path)
        offsetSend(record, offsetSel, CGVector(dx: 0, dy: 0))
        var failure: AnyObject?
        return withUnsafeMutablePointer(to: &failure) { error in
            synthesizeSend(record, synthesizeSel, error)
        }
    }

    /// Re-read the located element just long enough to reject a transition or
    /// moving row, then use the fresh frame for direct synthesis. If the UI is
    /// moving, XCTest's public tap is safer because it performs its own final
    /// hit-test immediately before dispatch.
    private static func tapLocated(_ control: Located) {
        // locate already hit-tested this control moments ago. Re-checking here
        // costs a full automation round trip that stalls during animation,
        // while the frame-stability proof above is what actually protects the
        // tap point. An overlay appearing in the millisecond gap is caught by
        // the post-tap verification of the expected outcome instead.
        guard let fresh = try? control.element.snapshot(), fresh.isEnabled,
              abs(fresh.frame.midX - control.frame.midX) <= 1,
              abs(fresh.frame.midY - control.frame.midY) <= 1,
              hitTest(frame: fresh.frame, { true }),
              fastTap(at: CGPoint(x: fresh.frame.midX, y: fresh.frame.midY)) else {
            control.element.tap()
            return
        }
    }

    /// XCTest's public tap waits for application quiescence before and after
    /// every event. After BlinkDive has already resolved, hit-tested and
    /// target-checked the control, rebuild the same touch event record and
    /// synthesize only that event. This private XCTest primitive is optional:
    /// any missing symbol or failure falls back to the public element tap.
    private static var orientationCache: (value: Int, at: TimeInterval)?
    private static var displayCache: UInt64?

    private static func fastTap(at point: CGPoint) -> Bool {
        guard let recordClass = NSClassFromString("XCSynthesizedEventRecord"),
              let pathClass = NSClassFromString("XCPointerEventPath"),
              let symbol = dlsym(dlopen(nil, RTLD_LAZY), "objc_msgSend") else { return false }
        let allocSel = NSSelectorFromString("alloc")
        let initRecordSel = NSSelectorFromString("initWithName:displayID:interfaceOrientation:")
        let initPathSel = NSSelectorFromString("initForTouchAtPoint:offset:")
        let liftSel = NSSelectorFromString("liftUpAtOffset:")
        let addSel = NSSelectorFromString("addPointerEventPath:")
        let offsetSel = NSSelectorFromString("setOriginalOffset:")
        let synthesizeSel = NSSelectorFromString("synthesizeWithError:")
        guard class_respondsToSelector(recordClass, initRecordSel),
              class_respondsToSelector(recordClass, addSel),
              class_respondsToSelector(recordClass, offsetSel),
              class_respondsToSelector(recordClass, synthesizeSel),
              class_respondsToSelector(pathClass, initPathSel),
              class_respondsToSelector(pathClass, liftSel) else { return false }

        typealias AllocSend = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        typealias RecordInitSend = @convention(c) (AnyObject, Selector, NSString, UInt64, Int) -> Unmanaged<AnyObject>?
        typealias PathInitSend = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Unmanaged<AnyObject>?
        typealias VoidDoubleSend = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias VoidObjectSend = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        typealias VoidVectorSend = @convention(c) (AnyObject, Selector, CGVector) -> Void
        typealias SynthesizeSend = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<AnyObject?>?) -> Bool
        let allocSend = unsafeBitCast(symbol, to: AllocSend.self)
        let recordInit = unsafeBitCast(symbol, to: RecordInitSend.self)
        let pathInit = unsafeBitCast(symbol, to: PathInitSend.self)
        let liftSend = unsafeBitCast(symbol, to: VoidDoubleSend.self)
        let addSend = unsafeBitCast(symbol, to: VoidObjectSend.self)
        let offsetSend = unsafeBitCast(symbol, to: VoidVectorSend.self)
        let synthesizeSend = unsafeBitCast(symbol, to: SynthesizeSend.self)

        guard let recordAlloc = allocSend(recordClass, allocSel),
              let pathAlloc = allocSend(pathClass, allocSel) else { return false }
        if displayCache == nil {
            displayCache = (XCUIScreen.main.value(forKey: "displayID") as? NSNumber)?.uint64Value ?? 0
        }
        let now = ProcessInfo.processInfo.systemUptime
        let orientation: Int
        if let cached = orientationCache, now - cached.at < 1 {
            orientation = cached.value
        } else {
            orientation = max(1, XCUIDevice.shared.orientation.rawValue)
            orientationCache = (orientation, now)
        }
        let displayID = displayCache ?? 0
        guard let recordRef = recordInit(recordAlloc.takeUnretainedValue(), initRecordSel,
                                         "BlinkDive reviewed tap" as NSString, displayID, orientation),
              let pathRef = pathInit(pathAlloc.takeUnretainedValue(), initPathSel, point, 0) else { return false }
        let record = recordRef.takeRetainedValue()
        let path = pathRef.takeRetainedValue()
        liftSend(path, liftSel, 0.05)
        addSend(record, addSel, path)
        offsetSend(record, offsetSel, CGVector(dx: 0, dy: 0))
        var failure: AnyObject?
        return withUnsafeMutablePointer(to: &failure) { error in
            synthesizeSend(record, synthesizeSel, error)
        }
    }

    // During a Settings transition XCTest may expose a button with a null
    // frame. Asking for isHittable then records a failure instead of returning
    // false. Keep the hit test lazy, even for elements that already exist.
    static func hitTest(frame: CGRect, _ evaluate: () -> Bool) -> Bool {
        guard !frame.isInfinite, frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.size.width.isFinite, frame.size.height.isFinite,
              frame.size.width > 0, frame.size.height > 0 else { return false }
        return evaluate()
    }

    private static func ready(_ button: XCUIElement) -> Bool {
        guard button.exists, let snapshot = try? button.snapshot(), snapshot.isEnabled else { return false }
        return hitTest(frame: snapshot.frame) { button.isHittable }
    }

    /// Reuse a known foreground page, including between separate spoken turns.
    /// Only navigate backwards on a confirmed Settings > General > About path.
    static func settingsPage(_ target: XCUIApplication, goal: Int) throws -> Int {
        if target.state != .runningForeground { target.activate() }
        guard target.wait(for: .runningForeground, timeout: 6) else { throw Halt("target") }
        func bar(_ name: String) -> XCUIElement {
            let aliases = PhonePlan.settingsTerms(name)
            return target.navigationBars.matching(
                NSPredicate(format: "identifier IN %@ OR label IN %@", aliases, aliases)).firstMatch
        }
        let root = target.buttons["com.apple.settings.general"]
        let about = bar("About"), general = bar("General")
        var previousDepth = 3
        var deadline = ProcessInfo.processInfo.systemUptime + 2
        repeat {
            try requireTarget(target)
            if ready(root) { return 0 }
            let depth = about.exists ? 2 : (general.exists ? 1 : 0)
            // Re-query while the new page settles. Never tap Back twice on
            // the same page, even if its navigation bar lingers after a tap.
            if depth > 0, depth < previousDepth {
                if goal >= depth { return depth }
                let nav = depth == 2 ? about : general
                let labels = depth == 2 ? PhonePlan.settingsTerms("General") : ["Settings", "设置", "設定"]
                let allowed = labels + ["Back", "返回", "上一頁"]
                let button = nav.buttons.matching(NSPredicate(format: "label IN %@", allowed)).firstMatch
                if ready(button) {
                    try requireTarget(target)
                    button.tap()
                    previousDepth = depth
                    deadline = ProcessInfo.processInfo.systemUptime + 2
                    continue
                }
            }
            Thread.sleep(forTimeInterval: 0.08)
        } while ProcessInfo.processInfo.systemUptime < deadline
        // A different, unrelated pane must not receive the next approved tap.
        // Launch a clean Settings view and re-check the expected controls.
        try requireTarget(target)
        target.launch()
        return 0
    }

    private static func launchFromHome(_ app: LiveNavigation.Destination, via: LiveNavigation.Launch,
                                       target: XCUIApplication) throws {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.press(.home)
        guard board.wait(for: .runningForeground, timeout: 4) else { throw Halt("target") }
        try requireTarget(board)
        // The first press returns to the previously used page. A second
        // press on the Home Screen returns to page one, even if the owner
        // started from a folder or a later page.
        let library = board.searchFields["dewey-search-field"]
        if via == .home || (library.exists && library.isHittable) {
            XCUIDevice.shared.press(.home)
            try requireTarget(board)
        }
        let match = NSPredicate(format: "label IN %@", app.names)
        var surface = board
        if via == .spotlight {
            // iOS only opens Spotlight for a drag, not a flick: the fastSwipe
            // experiment in testFastFlickOpensSpotlightAndPages documents this.
            let start = board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.37))
            start.press(forDuration: 0.12, thenDragTo: board.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82)))
            let search = XCUIApplication(bundleIdentifier: "com.apple.Spotlight")
            if search.state == .runningForeground { surface = search }
            try requireTarget(surface)
            let fields = resolve(surface.searchFields, timeout: 1).filter { $0.isHittable && $0.identifier != "dewey-search-field" }
            guard fields.count <= 1 else { throw Halt("ambiguous") }
            // First-run keyboard tips and some iOS versions expose no
            // editable Spotlight field. Never dismiss onboarding or type
            // blindly. The only fallback is the requested system bundle.
            guard let field = fields.first, field.isEnabled,
                  surface.keyboards.keys.firstMatch.exists || board.keyboards.keys.firstMatch.exists else {
                #if targetEnvironment(simulator)
                recordLaunchPage(via, page: 0)
                #endif
                try requireTarget(surface)
                target.activate()
                return
            }
            guard surface.secureTextFields.count == 0,
                  (field.value as? String ?? "").isEmpty || field.value as? String == field.placeholderValue else {
                throw Halt("blocked")
            }
            try requireTarget(surface)
            if !fastTap(at: CGPoint(x: field.frame.midX, y: field.frame.midY)) {
                field.tap()
            }
            if !fastType(app.title(Locale.current)) {
                field.typeText(app.title(Locale.current))
            }
        }
        let pages = via == .home ? 3 : 1
        for page in 0..<pages {
            try requireTarget(surface)
            let bounds = surface.frame
            let query = surface.icons.matching(match)
            // A matching off-screen icon exists even before Spotlight shows
            // its first results. Wait for a visible match, not mere existence.
            let deadline = ProcessInfo.processInfo.systemUptime + (via == .spotlight ? 1.8 : 0.35)
            var icons = [XCUIElement]()
            repeat {
                icons = query.allElementsBoundByAccessibilityElement.filter { icon in
                    let frame = icon.frame
                    guard !frame.isEmpty, bounds.contains(CGPoint(x: frame.midX, y: frame.midY)),
                          icon.isEnabled else { return false }
                    return icon.isHittable
                }
                if !icons.isEmpty || ProcessInfo.processInfo.systemUptime >= deadline { break }
                Thread.sleep(forTimeInterval: 0.12)
            } while true
            #if targetEnvironment(simulator)
            recordLaunchPage(via, page: page)
            #endif
            guard icons.count <= 1 else { throw Halt("ambiguous") }
            if let icon = icons.first {
                try requireTarget(surface)
                guard icon.exists, icon.isHittable, app.names.contains(icon.label) else { throw Halt("missing") }
                if !fastTap(at: CGPoint(x: icon.frame.midX, y: icon.frame.midY)) {
                    icon.tap()
                }
                if target.wait(for: .runningForeground, timeout: 2.5) { return }
                // Simulator and Home Screen occasionally consume an otherwise
                // valid icon tap without activating the app. The destination
                // is one of BlinkDive's constant system bundle identifiers,
                // so a direct activation is a safe fallback for that same
                // approved target rather than a retry of the tap.
                target.activate()
                guard target.wait(for: .runningForeground, timeout: 4) else { throw Halt("target") }
                return
            }
            if page + 1 < pages { board.swipeLeft() }
        }
        // App Library-only apps and OS versions without accessible icons.
        try requireTarget(surface)
        target.activate()
    }

    #if targetEnvironment(simulator)
    private static func recordLaunchPage(_ route: LiveNavigation.Launch, page: Int) {
        let name = "Before-" + route.rawValue + "-" + String(page)
        XCTContext.runActivity(named: name) { activity in
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            activity.add(shot)
        }
    }
    #endif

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


    /// Device identifiers are not dangerous to tap, but they are unnecessary
    /// diagnostic context. They are scrubbed only from scenes/OCR evidence;
    /// the deterministic live serial-number feature has its own redaction path.
    private static func privateIdentifier(_ text: String) -> Bool {
        let words = ["serial number", "imei", "meid", "iccid", "eid", "udid", "phone number",
                     "wi-fi address", "wifi address", "mac address", "序列号", "序列號", "序號",
                     "電話號碼", "电话号码", "无线局域网地址", "無線區域網路位址"]
        return words.contains { text.localizedCaseInsensitiveContains($0) }
    }

    private static func hiddenFromScene(_ text: String) -> Bool {
        sensitive(text) || privateIdentifier(text)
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

    private static func locate(_ app: XCUIApplication, terms: [String], scrolls: Int, editing: Bool = false,
                               needsHittable: Bool = true) throws -> Located {
        let tests = terms.flatMap { term -> [NSPredicate] in
            // Accessibility labels often append state or a value after a
            // comma. Prefix forms are deliberately delimiter-bound: a short
            // approved word never matches an unrelated longer label.
            [NSPredicate(format: "label == %@ OR identifier == %@", term, term),
             NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                         term + ", ", term + "，", term + " · ")]
        }
        let test = NSCompoundPredicate(orPredicateWithSubpredicates: tests)
        let kinds: [XCUIElement.ElementType] = editing ? [.textField, .searchField, .textView] :
            [.button, .cell, .staticText, .link, .switch, .image, .other]
        for attempt in 0...scrolls {
            let query = app.descendants(matching: .any).matching(test)
            // Attribute reads on XCUIElement are separate automation round trips.
            // Take one coherent snapshot per match, then hit-test only controls
            // whose snapshot already has the requested type, label and enabled state.
            let locateStart = ProcessInfo.processInfo.systemUptime
            let raw = resolve(query, timeout: attempt == 0 ? 1.6 : 0.5)
            let resolveEnd = ProcessInfo.processInfo.systemUptime
            var snapshots = 0
            let candidates = raw.compactMap { element -> Located? in
                guard let snapshot = try? element.snapshot(), kinds.contains(snapshot.elementType), snapshot.isEnabled else { return nil }
                snapshots += 1
                // Hit-testing is only needed when the caller will tap. Each
                // evaluation is a separate automation round trip that can
                // stall for seconds while the keyboard or a page is animating;
                // focus re-validation never taps and must not pay for it.
                guard hitTest(frame: snapshot.frame, { !needsHittable || element.isHittable }) else { return nil }
                return Located(element: element, label: snapshot.label, frame: snapshot.frame,
                               enabled: snapshot.isEnabled, focused: snapshot.hasFocus)
            }
            #if targetEnvironment(simulator)
            print("Locate timings ms query=\(Int((resolveEnd - locateStart) * 1000)) total=\(Int((ProcessInfo.processInfo.systemUptime - locateStart) * 1000)) raw=\(raw.count) snapshots=\(snapshots) candidates=\(candidates.count)")
            #endif
            if let first = candidates.first {
                if candidates.count == 1 { return first }
                let rect = first.frame
                guard candidates.dropFirst().allSatisfy({ rect.contains($0.frame) || $0.frame.contains(rect) }) else {
                    throw Halt("ambiguous")
                }
                return first
            }
            if attempt < scrolls { try requireTarget(app); if !fastSwipe(in: app, direction: "up") { app.swipeUp() } }
        }
        throw Halt("missing")
    }


    private static func screenBounds(_ app: XCUIApplication) -> CGRect {
        let window = app.windows.firstMatch.frame
        return window.size.width > 0 && window.size.height > 0 ? window : UIScreen.main.bounds
    }

    /// OCR is a bounded fallback for custom controls that do not expose useful
    /// accessibility labels. It runs only for coordinate evidence or when a
    /// failure scene has too little accessibility structure, never on the
    /// ordinary happy path, and never when a secure field or alert is present.
    private static func visibleText(in app: XCUIApplication) -> [PhoneScene.Element] {
        guard app.secureTextFields.count == 0, !app.alerts.firstMatch.exists else { return [] }
        let image = XCUIScreen.main.screenshot().image
        guard let cgImage = image.cgImage else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        let orientation: CGImagePropertyOrientation = switch image.imageOrientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
        do {
            try VNImageRequestHandler(cgImage: cgImage, orientation: orientation).perform([request])
        } catch { return [] }
        guard let results = request.results else { return [] }
        var marks = [PhoneScene.Element]()
        for observation in results {
            guard observation.confidence >= 0.35, let text = observation.topCandidates(1).first?.string else { continue }
            let clean = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.utf16.count <= 96, !hiddenFromScene(clean) else { continue }
            let box = observation.boundingBox
            let x = Int((box.origin.x + box.size.width / 2) * 1000)
            let y = Int((1 - (box.origin.y + box.size.height / 2)) * 1000)
            let mark = PhoneScene.Element(kind: "visible text", label: String(clean.prefix(96)),
                                          x: x, y: y,
                                          width: Int(box.size.width * 1000), height: Int(box.size.height * 1000))
            if !marks.contains(where: { $0.label == mark.label && abs($0.x - mark.x) < 12 && abs($0.y - mark.y) < 12 }) {
                marks.append(mark)
            }
            if marks.count >= 32 { break }
        }
        // OCR often splits an identifier label and its value into neighboring
        // lines. Suppress the whole row, not merely the line containing words
        // such as "Serial Number".
        let privateRows = marks.filter { privateIdentifier($0.label) }
        if !privateRows.isEmpty {
            marks.removeAll { mark in
                privateRows.contains { row in abs(row.y - mark.y) <= max(24, row.height / 2 + mark.height / 2 + 8) }
            }
        }
        return marks
    }

    private static func sameText(_ candidate: String, _ target: String) -> Bool {
        func clean(_ text: String) -> String {
            text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let a = clean(candidate), b = clean(target)
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || (b.utf16.count >= 2 && a.contains(b)) || (a.utf16.count >= 2 && b.contains(a))
    }

    private static func contains(_ element: PhoneScene.Element, x: Int, y: Int) -> Bool {
        // OCR and accessibility frames are approximate. A small normalized
        // tolerance avoids rejecting the control the evidence was attached to,
        // while still requiring the reviewed point to be inside its vicinity.
        abs(x - element.x) <= element.width / 2 + 22 && abs(y - element.y) <= element.height / 2 + 22
    }

    static func coordinateEvidence(in app: XCUIApplication, label: String, x: Int, y: Int) -> Bool {
        var elements = scene(app)?.elements ?? []
        // A screen can expose enough accessibility structure to suppress the
        // diagnostic OCR fallback while still missing the custom control being
        // approved. Coordinate proof therefore checks visible text directly.
        elements.append(contentsOf: visibleText(in: app))
        return elements.contains { sameText($0.label, label) && contains($0, x: x, y: y) }
    }

    static func normalizedCoordinate(in app: XCUIApplication, x: Int, y: Int) throws -> XCUICoordinate {
        guard (0...1000).contains(x), (0...1000).contains(y) else { throw Halt("missing") }
        let bounds = screenBounds(app)
        let point = CGPoint(x: bounds.origin.x + bounds.size.width * CGFloat(x) / 1000,
                            y: bounds.origin.y + bounds.size.height * CGFloat(y) / 1000)
        guard point.x >= bounds.origin.x, point.x <= bounds.origin.x + bounds.size.width,
              point.y >= bounds.origin.y, point.y <= bounds.origin.y + bounds.size.height else { throw Halt("missing") }
        let base = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let origin = base.screenPoint
        return base.withOffset(CGVector(dx: point.x - origin.x, dy: point.y - origin.y))
    }

    /// Capture a small interactive-control summary after a failure only. The
    /// snapshot is intentionally not gathered on the happy path because deep
    /// accessibility trees can be expensive. Secure fields, alerts and sensitive
    /// identifiers are excluded; sparse scenes may add bounded visible text as a
    /// local fallback. Coordinates are normalized before they leave the runner.
    static func scene(_ app: XCUIApplication) -> PhoneScene? {
        guard let root = try? app.snapshot() else { return nil }
        // Application elements do not always expose a useful frame. Screen
        // coordinates are the same coordinate space used by element snapshots.
        let bounds = screenBounds(app)
        var elements = [PhoneScene.Element]()
        var truncated = false

        func kind(of type: XCUIElement.ElementType) -> String? {
            switch type {
            case .button: return "button"
            case .cell: return "cell"
            case .link: return "link"
            case .switch: return "switch"
            case .textField: return "text field"
            case .searchField: return "search field"
            case .textView: return "text view"
            case .navigationBar: return "navigation bar"
            default: return nil
            }
        }

        func accessibleLabel(_ node: XCUIElementSnapshot) -> String {
            if !node.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return node.label }
            // Rows in system apps often expose their text on children rather
            // than on the interactive cell itself. Keep only a short local
            // summary; it never leaves the phone except in the diagnostic
            // correction flow owned by the app.
            if node.children.contains(where: { privateIdentifier($0.label) }) { return "" }
            let parts = node.children.compactMap { child -> String? in
                guard child.elementType == .staticText || child.elementType == .button else { return nil }
                let text = child.label.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty || hiddenFromScene(text) ? nil : text
            }
            return parts.prefix(2).joined(separator: " ")
        }

        func walk(_ node: XCUIElementSnapshot, depth: Int) {
            guard elements.count < 48 else { truncated = true; return }
            if depth > 22 { truncated = true; return }
            let label = accessibleLabel(node)
            if let kind = kind(of: node.elementType), node.isEnabled,
               !hiddenFromScene(label), node.elementType != .secureTextField,
               let element = PhoneScene.sanitized(kind: kind, label: label, frame: node.frame, in: bounds),
               !elements.contains(where: { $0.kind == element.kind && $0.label == element.label &&
                   abs($0.x - element.x) < 4 && abs($0.y - element.y) < 4 }) {
                elements.append(element)
            }
            for child in node.children {
                walk(child, depth: depth + 1)
                if elements.count >= 48 { truncated = true; return }
            }
        }
        walk(root, depth: 0)
        if elements.count < 8 {
            for mark in visibleText(in: app) {
                guard elements.count < 48 else { truncated = true; break }
                if !elements.contains(where: { $0.label == mark.label && abs($0.x - mark.x) < 12 && abs($0.y - mark.y) < 12 }) {
                    elements.append(mark)
                }
            }
        }
        return elements.isEmpty ? nil : PhoneScene(elements: elements, truncated: truncated)
    }

    private static func read(_ app: XCUIApplication, plan: PhonePlan) throws -> (String, String) {
        let labels = plan.alternatives(plan.expected)
        guard !sensitive(plan.expected) else { throw Halt("blocked") }
        let tests = labels.map { NSPredicate(format: "label == %@ OR label BEGINSWITH %@ OR label BEGINSWITH %@",
                                             $0, $0 + ", ", $0 + "，") }
        let matches = app.descendants(matching: .any).matching(NSCompoundPredicate(orPredicateWithSubpredicates: tests))
        let bounds = screenBounds(app)
        for element in resolve(matches, timeout: 3) {
            guard element.elementType != .secureTextField else { continue }
            // Proof requires visible text, not hit-testability. Search results
            // and rows partly covered by a keyboard can be valid destinations
            // even though XCTest correctly refuses to tap them.
            let frame = element.frame
            guard hitTest(frame: frame, { true }),
                  bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else { continue }
            let text = element.label
            guard let name = labels.first(where: { text == $0 || text.hasPrefix($0 + ", ") ||
                text.hasPrefix($0 + "，") }) else { continue }
            let tail = String(text.dropFirst(name.count)).trimmingCharacters(in: CharacterSet(charactersIn: "，, "))
            var fieldValue = ""
            if plan.steps[0].value == "com.apple.Preferences" {
                fieldValue = tail.isEmpty ? (element.value as? String ?? "") : tail
                if fieldValue.isEmpty, labels.contains("iOS Version") || labels.contains("Model Name") || labels.contains("Serial Number") {
                    let rect = element.frame
                    let adjacent = app.staticTexts.allElementsBoundByIndex.filter {
                        let other = $0.frame
                        return abs(other.midY - rect.midY) < 9 && other.minX > rect.midX && !labels.contains($0.label)
                    }
                    if adjacent.count == 1 { fieldValue = adjacent[0].label }
                }
            }
            let value = String(fieldValue.prefix(180)).trimmingCharacters(in: .whitespacesAndNewlines)
            if DeviceReceipt(count: plan.steps.count, label: name, value: value, returned: true).verifies(plan) {
                return (name, value)
            }
        }
        throw Halt("proof")
    }
}
