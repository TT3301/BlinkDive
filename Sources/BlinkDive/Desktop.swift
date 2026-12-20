import AppKit
import ApplicationServices
import CoreGraphics
import CryptoKit
import DiveCore
import ScreenCaptureKit
import Vision

/// Marks events synthesized by BlinkDive itself so the user-takeover monitor
/// can tell them apart from physical input regardless of how the window
/// server attributes their source process.
public enum SynthesizedEventTag {
    public static let value: Int64 = 0x626C6E6B
}

extension CGEvent {
    public func postTagged(tap: CGEventTapLocation) {
        setIntegerValueField(.eventSourceUserData, value: SynthesizedEventTag.value)
        post(tap: tap)
    }
}

enum RecognitionMode: Equatable, Sendable {
    case fast, accurate
}

@MainActor
enum Desktop {
    private enum Failure: LocalizedError {
        case noWindow
        case windowChanged
        case windowUnavailable
        case screenPermission
        case accessibilityPermission
        case captureFailed
        case recognitionFailed
        case targetNotVisible
        case pointerMoved
        case invalidText
        case noEditableFocus
        case secureInputFocused

        var errorDescription: String? {
            switch self {
            case .noWindow:
                return "No visible external application window is available."
            case .windowChanged:
                return "The target window changed. Try again."
            case .windowUnavailable:
                return "The target window is no longer visible."
            case .screenPermission:
                return "Allow BlinkDive to record this screen in System Settings, then try again."
            case .accessibilityPermission:
                return "Allow BlinkDive to control this Mac in Accessibility settings, then try again."
            case .captureFailed:
                return "The window could not be captured."
            case .recognitionFailed:
                return "Visible text could not be recognized."
            case .targetNotVisible:
                return "The target is covered or no longer visible."
            case .pointerMoved:
                return "Pointer moved. Stopped."
            case .invalidText:
                return "Use 1–128 plain characters on one line."
            case .noEditableFocus:
                return "Keep focus in a non-secure editable text control in the target window."
            case .secureInputFocused:
                return "Key presses are blocked while a secure password field is focused."
            }
        }
    }

    private static var requestedScreenPermission = false
    private static var requestedAccessibilityPermission = false

    static func current(streamBadge: DiveCore.Window? = nil) throws -> DiveCore.Window {
        let ownPID = Int32(ProcessInfo.processInfo.processIdentifier)
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { throw Failure.noWindow }
        let pid = frontmost.processIdentifier
        guard pid != ownPID else { throw Failure.noWindow }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let entries = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            throw Failure.noWindow
        }
        var skippedBadge = false
        for entry in entries {
            guard number(entry[kCGWindowOwnerPID as String])?.int32Value == pid,
                  let id = number(entry[kCGWindowNumber as String])?.uint32Value,
                  number(entry[kCGWindowLayer as String])?.int32Value == 0,
                  (number(entry[kCGWindowAlpha as String])?.doubleValue ?? 1) > 0,
                  let boundsDictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  bounds.width >= 8, bounds.height >= 8
            else { continue }
            let window = DiveCore.Window(pid: pid, id: id, bounds: bounds)
            if !skippedBadge, window == streamBadge {
                skippedBadge = true
                continue
            }
            if skippedBadge {
                let app = AXUIElementCreateApplication(pid)
                guard let focused = copyElementAttribute(app, kAXFocusedWindowAttribute),
                      let target = axWindow(for: window), CFEqual(focused, target)
                else { throw Failure.windowChanged }
            }
            return window
        }
        throw Failure.noWindow
    }

    static func labels(in window: DiveCore.Window, recognition: Recognition = Recognition(),
                       mode: RecognitionMode = .accurate,
                       onAccessibility: (([DiveCore.Label]) -> Void)? = nil) async throws -> [DiveCore.Label] {
        let timing = Timings()
        try validate(window)
        async let accessible = Task.detached(priority: .userInitiated) {
            axLabels(in: window)
        }.value
        guard CGPreflightScreenCaptureAccess() else {
            requestScreenPermissionOnce()
            let fallback = await accessible
            guard !fallback.isEmpty else { throw Failure.screenPermission }
            return DiveCore.Label.merge([], fallback)
        }
        async let recognized = recognition.read(try await capture(window), in: window, mode: mode)
        let labels = await accessible
        timing.record("accessibility")
        try Task.checkCancellation()
        if !labels.isEmpty, let onAccessibility {
            onAccessibility(DiveCore.Label.merge([], labels))
        }
        let merged = DiveCore.Label.merge(try await recognized, labels)
        try Task.checkCancellation()
        timing.record("labels")
        return merged
    }

    static func controls(in window: DiveCore.Window) async throws -> [DiveCore.Label] {
        try validate(window)
        try ensureAccessibility()
        return await Task.detached(priority: .userInitiated) {
            axLabels(in: window, controlsOnly: true).filter { $0.actionRole != nil }
        }.value
    }

    static func perform(_ action: DiveCore.Action, in window: DiveCore.Window,
                        streamBadge: DiveCore.Window? = nil, editor: AXUIElement? = nil) async throws {
        try Task.checkCancellation()
        try validate(window, streamBadge: streamBadge)
        try ensureAccessibility()
        switch action {
        case .click(let label):
            try await click(label, in: window, streamBadge: streamBadge)
        case .scroll(let up, let lines):
            try scroll(up: up, lines: lines, in: window)
        case .type(let text):
            try await type(text, in: window, editor: editor)
        case .typeIn(let label, let text, let submit):
            try await click(label, in: window, streamBadge: streamBadge)
            await pause(35)
            try validate(window, streamBadge: streamBadge)
            guard editableFocusMatches(label, in: window) else { throw Failure.noEditableFocus }
            try await type(text, in: window, editor: editor)
            if submit {
                guard editableFocusMatches(label, in: window) else { throw Failure.noEditableFocus }
                try await press(.return, in: window)
            }
        case .key(let key):
            try await press(key, in: window)
        case .shortcut(let shortcut):
            try await press(shortcut, in: window)
        case .openApplication(let name):
            try await openApplication(named: name, in: window)
        case .openAddress(let address):
            try openAddress(address, in: window)
        case .clickPoint(let x, let y, _, let kind):
            try await clickPoint(x: x, y: y, kind: kind, in: window, streamBadge: streamBadge)
        case .drag(let fromX, let fromY, let toX, let toY, _):
            try await drag(fromX: fromX, fromY: fromY, toX: toX, toY: toY,
                           in: window, streamBadge: streamBadge)
        }
    }

    private static func validate(_ window: DiveCore.Window, streamBadge: DiveCore.Window? = nil) throws {
        // Enumerating every on-screen window before each click is needlessly slow
        // in a tracking loop. Query the pinned target directly; the final AX
        // hit-test still proves that another window is not covering the point.
        _ = streamBadge
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid else {
            throw Failure.windowChanged
        }
        let options: CGWindowListOption = [.optionIncludingWindow, .excludeDesktopElements]
        guard let entries = CGWindowListCopyWindowInfo(options, window.id) as? [[String: Any]],
              let entry = entries.first,
              number(entry[kCGWindowOwnerPID as String])?.int32Value == window.pid,
              number(entry[kCGWindowLayer as String])?.int32Value == 0,
              (number(entry[kCGWindowAlpha as String])?.doubleValue ?? 1) > 0,
              let boundsDictionary = entry[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
              bounds == window.bounds
        else { throw Failure.windowChanged }
    }

    private static func number(_ value: Any?) -> NSNumber? {
        value as? NSNumber
    }

    private static func requestScreenPermissionOnce() {
        guard !requestedScreenPermission else { return }
        requestedScreenPermission = true
        _ = CGRequestScreenCaptureAccess()
    }

    private static func ensureAccessibility() throws {
        guard !AXIsProcessTrusted() else { return }
        if !requestedAccessibilityPermission {
            requestedAccessibilityPermission = true
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        throw Failure.accessibilityPermission
    }

    private static func capture(_ window: DiveCore.Window, maxDimension: Int = 4096) async throws -> CGImage {
        guard let content = try? await SCShareableContent.current,
              let scWindow = content.windows.first(where: {
                  $0.windowID == window.id && $0.owningApplication?.processID == window.pid
              })
        else { throw Failure.windowUnavailable }
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let configuration = SCStreamConfiguration()
        let pointScale = max(CGFloat(filter.pointPixelScale), 1)
        var width = max(1, Int((window.bounds.width * pointScale).rounded()))
        var height = max(1, Int((window.bounds.height * pointScale).rounded()))
        let longest = max(width, height)
        if longest > maxDimension {
            let factor = Double(maxDimension) / Double(longest)
            width = max(1, Int((Double(width) * factor).rounded()))
            height = max(1, Int((Double(height) * factor).rounded()))
        }
        configuration.width = width
        configuration.height = height
        configuration.scalesToFit = true
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.captureResolution = .best
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        } catch {
            throw Failure.captureFailed
        }
    }

    static func captureFrame(in window: DiveCore.Window) async throws -> CGImage {
        try await capture(window, maxDimension: 1024)
    }

    static func bitmapDigest(_ image: CGImage) -> Data? {
        guard !image.isMask, let bytes = image.dataProvider?.data,
              CFDataGetLength(bytes) == image.bytesPerRow * image.height else { return nil }
        return Data(SHA256.hash(data: bytes as Data))
    }

    static func videoJPEG(_ image: CGImage, maxDimension: Int = 1024, quality: CGFloat = 0.65) -> Data? {
        guard image.width > 0, image.height > 0, maxDimension > 0 else { return nil }
        let scale = min(1, Double(maxDimension) / Double(max(image.width, image.height)))
        let width = max(1, Int((Double(image.width) * scale).rounded(.down)))
        let height = max(1, Int((Double(image.height) * scale).rounded(.down)))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(
            using: .jpeg, properties: [.compressionFactor: quality]
        )
    }

    // Dictation and short preview edits may share recognition for identical
    // frames. Each read still takes a fresh Accessibility snapshot and image.
    actor Recognition {
        private struct Frame: Equatable {
            let window: DiveCore.Window
            let mode: RecognitionMode
            let width, height, stride, bitsPerComponent, bitsPerPixel: Int
            let bitmap: CGBitmapInfo
            let colorSpace: CGColorSpace
            let digest: SHA256.Digest

            init?(_ image: CGImage, in window: DiveCore.Window, mode: RecognitionMode) {
                guard !image.isMask, image.decode == nil, let space = image.colorSpace,
                      let bytes = image.dataProvider?.data,
                      CFDataGetLength(bytes) == image.bytesPerRow * image.height else { return nil }
                self.window = window
                self.mode = mode
                width = image.width
                height = image.height
                stride = image.bytesPerRow
                bitsPerComponent = image.bitsPerComponent
                bitsPerPixel = image.bitsPerPixel
                bitmap = image.bitmapInfo
                colorSpace = space
                digest = SHA256.hash(data: bytes as Data)
            }
        }

        private var last: (frame: Frame, result: Task<[DiveCore.Label], Error>)?

        func read(_ image: CGImage, in window: DiveCore.Window, mode: RecognitionMode) async throws -> [DiveCore.Label] {
            try Task.checkCancellation()
            let timing = Timings()
            guard let frame = Frame(image, in: window, mode: mode) else {
                return try await Desktop.recognize(image, windowSize: window.bounds.size, mode: mode)
            }
            try Task.checkCancellation()
            if let last, last.frame == frame {
                timing.record("ocr_reuse")
                return try await last.result.value
            }
            let result = Task { try await Desktop.recognize(image, windowSize: window.bounds.size, mode: mode) }
            last = (frame, result)
            do {
                return try await result.value
            } catch {
                if last?.result == result { last = nil }
                throw error
            }
        }
    }

    /// Vision OCR defaults to the request language list. English-only
    /// recognition drops Chinese labels on web, Electron and custom-drawn UI.
    nonisolated static func ocrRecognitionLanguages(preferred: [String] = Locale.preferredLanguages) -> [String] {
        var languages = ["en-US"]
        let wantsTraditional = preferred.contains {
            $0.hasPrefix("zh-Hant") || $0.hasPrefix("zh-TW") || $0.hasPrefix("zh-HK") || $0.hasPrefix("zh-MO")
        }
        if wantsTraditional {
            languages.insert("zh-Hant", at: 0)
            languages.append("zh-Hans")
        } else {
            languages.insert("zh-Hans", at: 0)
            languages.append("zh-Hant")
        }
        return languages
    }

    private static func recognize(_ image: CGImage, windowSize: CGSize,
                                  mode: RecognitionMode) async throws -> [DiveCore.Label] {
        do {
            return try await Task.detached(priority: .userInitiated) {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = mode == .fast ? .fast : .accurate
                request.recognitionLanguages = Self.ocrRecognitionLanguages()
                request.usesLanguageCorrection = true
                request.minimumTextHeight = 0.008
                let handler = VNImageRequestHandler(cgImage: image, options: [:])
                let timing = Timings()
                try handler.perform([request])
                timing.record(mode == .fast ? "ocr_fast" : "ocr")
                return (request.results ?? []).compactMap { observation in
                    guard let candidate = observation.topCandidates(1).first else { return nil }
                    let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, text.count <= 120 else { return nil }
                    let box = observation.boundingBox
                    let rect = CGRect(x: box.minX * windowSize.width,
                                      y: (1 - box.maxY) * windowSize.height,
                                      width: box.width * windowSize.width,
                                      height: box.height * windowSize.height)
                    guard rect.width >= 2, rect.height >= 2,
                          rect.intersects(CGRect(origin: .zero, size: windowSize))
                    else { return nil }
                    return DiveCore.Label(text, rect)
                }
            }.value
        } catch {
            throw Failure.recognitionFailed
        }
    }

    nonisolated private static func axLabels(in window: DiveCore.Window,
                                             controlsOnly: Bool = false) -> [DiveCore.Label] {
        guard AXIsProcessTrusted(), let target = axWindow(for: window) else { return [] }
        var labels = [DiveCore.Label]()
        var budget = 1600
        collectAXLabels(target, window: window, controlsOnly: controlsOnly,
                        depth: 0, budget: &budget, labels: &labels)
        return labels
    }

    nonisolated private static func axWindow(for window: DiveCore.Window) -> AXUIElement? {
        let application = AXUIElementCreateApplication(window.pid)
        guard let windows: [AXUIElement] = copyAttribute(application, kAXWindowsAttribute) else { return nil }
        return windows.first { element in
            guard let position: CGPoint = copyValueAttribute(element, kAXPositionAttribute),
                  let size: CGSize = copyValueAttribute(element, kAXSizeAttribute)
            else { return false }
            return abs(position.x - window.bounds.minX) < 2 &&
                abs(position.y - window.bounds.minY) < 2 &&
                abs(size.width - window.bounds.width) < 2 &&
                abs(size.height - window.bounds.height) < 2
        }
    }

    nonisolated private static func collectAXLabels(_ element: AXUIElement,
                                                    window: DiveCore.Window, controlsOnly: Bool, depth: Int,
                                                    budget: inout Int, labels: inout [DiveCore.Label]) {
        guard depth <= 13, budget > 0, labels.count < 700 else { return }
        budget -= 1
        let actionRoles: Set<String> = [
            "AXButton", "AXLink", "AXRadioButton", "AXCheckBox",
            "AXMenuButton", "AXPopUpButton", "AXTab"
        ]
        let textRoles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea"]
        // Named tracking needs only controls. Keep walking children of every role.
        if let role: String = copyAttribute(element, kAXRoleAttribute),
           actionRoles.contains(role) || (!controlsOnly && textRoles.contains(role)),
           let position: CGPoint = copyValueAttribute(element, kAXPositionAttribute),
           let size: CGSize = copyValueAttribute(element, kAXSizeAttribute),
           size.width >= 2, size.height >= 2 {
            let screenRect = CGRect(origin: position, size: size)
            let visible = screenRect.intersection(window.bounds)
            if !visible.isNull, visible.width >= 2, visible.height >= 2 {
                let subrole: String? = copyAttribute(element, kAXSubroleAttribute)
                let secure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
                let center = CGPoint(x: visible.midX, y: visible.midY)
                if !secure, hitElement(at: center).map({ isSameOrDescendant($0, of: element) }) == true {
                    let search = role == kAXTextFieldRole && isSearchField(element, subrole: subrole)
                    if let text = search ? "Search" : labelText(element) {
                        let enabled = boolAttribute(element, kAXEnabledAttribute) == true
                        let actionRole = (actionRoles.contains(role) || search) && enabled ? role : nil
                        let focused = boolAttribute(element, kAXFocusedAttribute)
                        let local = visible.offsetBy(dx: -window.bounds.minX, dy: -window.bounds.minY)
                        let supportsCheck = actionRole == "AXCheckBox" || actionRole == "AXRadioButton"
                        let checked = supportsCheck && !controlsOnly ? checkState(element) : nil
                        labels.append(DiveCore.Label(text, local, actionRole: actionRole, isChecked: checked,
                                                     isStaticText: role == "AXStaticText", isFocused: focused,
                                                     semanticRole: role))
                    }
                }
            }
        }
        let visibleChildren: [AXUIElement]? = copyAttribute(element, kAXVisibleChildrenAttribute)
        let children: [AXUIElement]? = visibleChildren ?? copyAttribute(element, kAXChildrenAttribute)
        guard let children else { return }
        for child in children where budget > 0 && labels.count < 700 {
            collectAXLabels(child, window: window, controlsOnly: controlsOnly,
                            depth: depth + 1, budget: &budget, labels: &labels)
        }
    }

    nonisolated private static func checkState(_ element: AXUIElement) -> Bool? {
        guard let value: NSNumber = copyAttribute(element, kAXValueAttribute),
              value == 0 || value == 1 else { return nil }
        return value.boolValue
    }

    nonisolated private static func isSearchField(_ element: AXUIElement, subrole: String?) -> Bool {
        if subrole == kAXSearchFieldSubrole { return true }
        // Never infer a field's purpose from the text someone typed into it.
        for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
            if let name: String = copyAttribute(element, key),
               ["search", "searchbox", "searchbar", "searchfield"].contains(normalize(name)) {
                return true
            }
        }
        return false
    }

    nonisolated private static func labelText(_ element: AXUIElement) -> String? {
        for key in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
            guard let value: String = copyAttribute(element, key) else { continue }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty && text.count <= 120 { return text }
        }
        return nil
    }

    nonisolated private static func copyAttribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    nonisolated private static func copyElementAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let object = value, CFGetTypeID(object) == AXUIElementGetTypeID()
        else { return nil }
        return unsafeBitCast(object, to: AXUIElement.self)
    }

    nonisolated private static func copyValueAttribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let object = value, CFGetTypeID(object) == AXValueGetTypeID()
        else { return nil }
        let axValue = unsafeBitCast(object, to: AXValue.self)
        if T.self == CGPoint.self {
            var point = CGPoint.zero
            guard AXValueGetType(axValue) == .cgPoint, AXValueGetValue(axValue, .cgPoint, &point) else { return nil }
            return point as? T
        }
        if T.self == CGSize.self {
            var size = CGSize.zero
            guard AXValueGetType(axValue) == .cgSize, AXValueGetValue(axValue, .cgSize, &size) else { return nil }
            return size as? T
        }
        if T.self == CGRect.self {
            var rect = CGRect.zero
            guard AXValueGetType(axValue) == .cgRect, AXValueGetValue(axValue, .cgRect, &rect) else { return nil }
            return rect as? T
        }
        return nil
    }

    nonisolated private static func boolAttribute(_ element: AXUIElement, _ name: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let object = value else { return nil }
        if let bool = object as? Bool { return bool }
        return (object as? NSNumber)?.boolValue
    }

    private static func click(_ label: DiveCore.Label, in window: DiveCore.Window,
                              streamBadge: DiveCore.Window?) async throws {
        let center = CGPoint(x: window.bounds.minX + label.rect.midX,
                             y: window.bounds.minY + label.rect.midY)
        guard streamBadge?.bounds.contains(center) != true else { throw Failure.targetNotVisible }
        try await clickAt(center, in: window, streamBadge: streamBadge)
    }

    private static func clickPoint(x: Int, y: Int, kind: PointClickKind, in window: DiveCore.Window,
                                   streamBadge: DiveCore.Window?) async throws {
        guard (0...1000).contains(x), (0...1000).contains(y) else { throw Failure.targetNotVisible }
        let center = CGPoint(
            x: window.bounds.minX + window.bounds.width * CGFloat(x) / 1000,
            y: window.bounds.minY + window.bounds.height * CGFloat(y) / 1000
        )
        guard streamBadge?.bounds.contains(center) != true else { throw Failure.targetNotVisible }
        try await clickAt(center, kind: kind, in: window, streamBadge: streamBadge)
    }

    private static func clickAt(_ center: CGPoint, kind: PointClickKind = .single,
                                in window: DiveCore.Window,
                                streamBadge: DiveCore.Window?) async throws {
        // Moving the pointer is not itself an action. Validate and hit-test once
        // immediately before pressing the button instead of paying for two AX reads.
        guard window.bounds.contains(center), isOnScreen(center) else { throw Failure.targetNotVisible }
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                 mouseCursorPosition: center, mouseButton: .left)
        else { throw Failure.targetNotVisible }
        let before = CGEvent(source: nil)?.location
        move.postTagged(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(4))
        if let now = CGEvent(source: nil)?.location, let before {
            let atTarget = hypot(now.x - center.x, now.y - center.y) <= 3
            let unmoved = hypot(now.x - before.x, now.y - before.y) <= 3
            // A hand on the mouse wins. A move that has not landed yet stays put.
            if !atTarget && !unmoved { throw Failure.pointerMoved }
        }
        try validate(window, streamBadge: streamBadge)
        try ensureActionPoint(center, in: window)
        try Task.checkCancellation()
        let button: CGMouseButton = kind == .secondary ? .right : .left
        let downType: CGEventType = kind == .secondary ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = kind == .secondary ? .rightMouseUp : .leftMouseUp
        let clickCount = kind == .double ? 2 : 1
        for clickIndex in 1...clickCount {
            guard let down = CGEvent(mouseEventSource: source, mouseType: downType,
                                     mouseCursorPosition: center, mouseButton: button),
                  let up = CGEvent(mouseEventSource: source, mouseType: upType,
                                   mouseCursorPosition: center, mouseButton: button)
            else { throw Failure.targetNotVisible }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            down.postTagged(tap: .cghidEventTap)
            let pressed = ProcessInfo.processInfo.systemUptime
            // Once the button is down, always release it, including on cancellation.
            await pause(6)
            up.postTagged(tap: .cghidEventTap)
            let released = ProcessInfo.processInfo.systemUptime
            Timings.event("mouse_down", at: pressed)
            Timings.event("mouse_up", at: released)
            if clickIndex < clickCount { await pause(35) }
        }
        try Task.checkCancellation()
    }

    private static func drag(fromX: Int, fromY: Int, toX: Int, toY: Int,
                             in window: DiveCore.Window, streamBadge: DiveCore.Window?) async throws {
        guard [fromX, fromY, toX, toY].allSatisfy({ (0...1000).contains($0) })
        else { throw Failure.targetNotVisible }
        func point(_ x: Int, _ y: Int) -> CGPoint {
            CGPoint(x: window.bounds.minX + window.bounds.width * CGFloat(x) / 1000,
                    y: window.bounds.minY + window.bounds.height * CGFloat(y) / 1000)
        }
        let start = point(fromX, fromY)
        let end = point(toX, toY)
        guard streamBadge?.bounds.contains(start) != true,
              streamBadge?.bounds.contains(end) != true
        else { throw Failure.targetNotVisible }
        try validate(window, streamBadge: streamBadge)
        try ensureActionPoint(start, in: window)
        try ensureActionPoint(end, in: window)
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                 mouseCursorPosition: start, mouseButton: .left),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                                 mouseCursorPosition: start, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                               mouseCursorPosition: end, mouseButton: .left)
        else { throw Failure.targetNotVisible }
        let steps = 14
        var dragEvents = [CGEvent]()
        for step in 1...steps {
            let progress = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: start.x + (end.x - start.x) * progress,
                                y: start.y + (end.y - start.y) * progress)
            guard let event = CGEvent(mouseEventSource: source, mouseType: .leftMouseDragged,
                                      mouseCursorPosition: point, mouseButton: .left)
            else { throw Failure.targetNotVisible }
            dragEvents.append(event)
        }
        let before = CGEvent(source: nil)?.location
        move.postTagged(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(4))
        if let now = CGEvent(source: nil)?.location, let before {
            let atTarget = hypot(now.x - start.x, now.y - start.y) <= 3
            let unmoved = hypot(now.x - before.x, now.y - before.y) <= 3
            if !atTarget && !unmoved { throw Failure.pointerMoved }
        }
        try validate(window, streamBadge: streamBadge)
        try ensureActionPoint(start, in: window)
        try Task.checkCancellation()
        down.postTagged(tap: .cghidEventTap)
        // Once the button is down, always release it, including on cancellation.
        await pause(8)
        for event in dragEvents {
            event.postTagged(tap: .cghidEventTap)
            await pause(11)
        }
        up.postTagged(tap: .cghidEventTap)
        try Task.checkCancellation()
    }

    private static func scroll(up: Bool, lines: Int, in window: DiveCore.Window) throws {
        let pointer = CGEvent(source: nil)?.location
        let windowCenter = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
        let center = pointer.map { window.bounds.contains($0) ? $0 : windowCenter } ?? windowCenter
        try ensureActionPoint(center, in: window)
        let source = CGEventSource(stateID: .combinedSessionState)
        let amount: Int32 = Int32(max(1, min(60, lines)) * (up ? 1 : -1))
        guard let event = CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1,
                                  wheel1: amount, wheel2: 0, wheel3: 0)
        else { throw Failure.targetNotVisible }
        event.location = center
        event.postTagged(tap: .cghidEventTap)
    }

    static func reviewedEditor(in window: DiveCore.Window) throws -> AXUIElement {
        try validate(window)
        try ensureAccessibility()
        guard let editor = focusedEditableControl(in: window.pid), elementVisible(editor, in: window)
        else { throw Failure.noEditableFocus }
        return editor
    }

    private static func press(_ key: KeyboardKey, in window: DiveCore.Window) async throws {
        try validate(window)
        guard !secureInputFocused(in: window.pid) else { throw Failure.secureInputFocused }
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode(key), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode(key), keyDown: false)
        else { throw Failure.invalidText }
        down.postTagged(tap: .cghidEventTap)
        await pause(5)
        up.postTagged(tap: .cghidEventTap)
    }

    static func applicationIdentifier(for window: DiveCore.Window) -> String? {
        NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier
    }

    static func exactApplication(named name: String) -> String? {
        guard ApplicationMatch.validRequest(name) else { return nil }
        return ApplicationMatch.exactMatch(name, in: installedApplications().map(\.name))
    }

    private static func openAddress(_ address: String, in window: DiveCore.Window) throws {
        try validate(window)
        guard let components = URLComponents(string: address),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host?.isEmpty == false, components.user == nil, components.password == nil,
              let url = components.url, address.utf16.count <= 2048
        else { throw Failure.invalidText }
        guard NSWorkspace.shared.open(url) else { throw Failure.targetNotVisible }
    }

    private static func openApplication(named name: String, in window: DiveCore.Window) async throws {
        try validate(window)
        guard ApplicationMatch.validRequest(name) else { throw Failure.invalidText }
        let installed = installedApplications()
        guard let match = ApplicationMatch.match(name, in: installed.map(\.name)),
              let application = installed.first(where: { $0.name == match })?.url
        else { throw Failure.targetNotVisible }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: application, configuration: configuration)
    }

    private static func installedApplications() -> [(name: String, url: URL)] {
        let manager = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications", isDirectory: true)
        ]
        var found = [String: URL]()
        for root in roots {
            let directories = [root, root.appendingPathComponent("Utilities", isDirectory: true)]
            for directory in directories {
                guard let entries = try? manager.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
                ) else { continue }
                for url in entries where url.pathExtension.lowercased() == "app" {
                    let name = url.deletingPathExtension().lastPathComponent
                    if found[name] == nil { found[name] = url }
                }
            }
        }
        return found.map { (name: $0.key, url: $0.value) }.sorted { $0.name < $1.name }
    }

    private static func press(_ shortcut: KeyboardShortcut, in window: DiveCore.Window) async throws {
        try validate(window)
        guard !secureInputFocused(in: window.pid) else { throw Failure.secureInputFocused }
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: shortcutKeyCode(shortcut), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: shortcutKeyCode(shortcut), keyDown: false)
        else { throw Failure.invalidText }
        var flags = CGEventFlags()
        if shortcut.usesCommand { flags.insert(.maskCommand) }
        if shortcut.usesControl { flags.insert(.maskControl) }
        if shortcut.usesShift { flags.insert(.maskShift) }
        down.flags = flags
        up.flags = flags
        down.postTagged(tap: .cghidEventTap)
        await pause(8)
        up.postTagged(tap: .cghidEventTap)
    }

    private static func shortcutKeyCode(_ shortcut: KeyboardShortcut) -> CGKeyCode {
        switch shortcut {
        case .commandA: return 0
        case .commandS: return 1
        case .commandF: return 3
        case .commandZ, .commandShiftZ: return 6
        case .commandX: return 7
        case .commandC: return 8
        case .commandV: return 9
        case .commandO: return 31
        case .commandT: return 17
        case .commandR: return 15
        case .commandLeftBracket: return 33
        case .commandRightBracket: return 30
        case .commandEqual: return 24
        case .commandMinus: return 27
        case .controlTab, .controlShiftTab: return 48
        case .commandN: return 45
        case .commandSpace: return 49
        }
    }

    private static func keyCode(_ key: KeyboardKey) -> CGKeyCode {
        switch key {
        case .return: return 36
        case .tab: return 48
        case .space: return 49
        case .escape: return 53
        case .left: return 123
        case .right: return 124
        case .down: return 125
        case .up: return 126
        }
    }

    private static func editableFocusMatches(_ label: DiveCore.Label, in window: DiveCore.Window) -> Bool {
        guard let focused = focusedEditableControl(in: window.pid),
              let position: CGPoint = copyValueAttribute(focused, kAXPositionAttribute),
              let size: CGSize = copyValueAttribute(focused, kAXSizeAttribute)
        else { return false }
        let focus = CGRect(origin: position, size: size)
        let target = label.rect.offsetBy(dx: window.bounds.minX, dy: window.bounds.minY).insetBy(dx: -3, dy: -3)
        return target.contains(CGPoint(x: focus.midX, y: focus.midY)) ||
            focus.contains(CGPoint(x: target.midX, y: target.midY))
    }

    private static func type(_ text: String, in window: DiveCore.Window, editor: AXUIElement?) async throws {
        guard !text.isEmpty, text.utf16.count <= 128,
              text.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Failure.invalidText }
        let initial = try reviewedEditor(in: window)
        if let editor, !CFEqual(editor, initial) { throw Failure.noEditableFocus }
        let source = CGEventSource(stateID: .combinedSessionState)
        for character in text {
            try Task.checkCancellation()
            try validate(window)
            guard let focused = focusedEditableControl(in: window.pid),
                  CFEqual(focused, initial), elementVisible(focused, in: window)
            else { throw Failure.noEditableFocus }
            let units = Array(character.utf16)
            guard units.count <= 20,
                  let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
            else { throw Failure.invalidText }
            units.withUnsafeBufferPointer { buffer in
                down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: buffer.baseAddress)
                up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: buffer.baseAddress)
            }
            down.postTagged(tap: .cghidEventTap)
            await pause(5)
            up.postTagged(tap: .cghidEventTap)
            await pause(2)
        }
    }

    private static func pause(_ milliseconds: UInt64) async {
        try? await Task.sleep(for: .milliseconds(milliseconds))
    }

    private static func secureInputFocused(in pid: Int32) -> Bool {
        let system = AXUIElementCreateSystemWide()
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &object) == .success,
              let value = object, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return false }
        let focused = unsafeBitCast(value, to: AXUIElement.self)
        var focusedPID = pid_t()
        guard AXUIElementGetPid(focused, &focusedPID) == .success, focusedPID == pid else { return false }
        let role: String? = copyAttribute(focused, kAXRoleAttribute)
        let subrole: String? = copyAttribute(focused, kAXSubroleAttribute)
        return role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    private static func focusedEditableControl(in pid: Int32) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var object: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &object) == .success,
              let value = object, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        let focused = unsafeBitCast(value, to: AXUIElement.self)
        var focusedPID = pid_t()
        guard AXUIElementGetPid(focused, &focusedPID) == .success, focusedPID == pid,
              let role: String = copyAttribute(focused, kAXRoleAttribute),
              ["AXTextField", "AXTextArea", "AXComboBox"].contains(role),
              (copyAttribute(focused, kAXSubroleAttribute) as String?) != "AXSecureTextField"
        else { return nil }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(focused, kAXValueAttribute as CFString, &settable) == .success,
              settable.boolValue
        else { return nil }
        return focused
    }

    private static func elementVisible(_ element: AXUIElement, in window: DiveCore.Window) -> Bool {
        guard let position: CGPoint = copyValueAttribute(element, kAXPositionAttribute),
              let size: CGSize = copyValueAttribute(element, kAXSizeAttribute)
        else { return false }
        let visible = CGRect(origin: position, size: size).intersection(window.bounds)
        guard !visible.isNull, visible.width >= 2, visible.height >= 2 else { return false }
        let center = CGPoint(x: visible.midX, y: visible.midY)
        return hitElement(at: center).map { isSameOrDescendant($0, of: element) } == true
    }

    private static func ensureActionPoint(_ point: CGPoint, in window: DiveCore.Window) throws {
        guard window.bounds.contains(point), isOnScreen(point),
              pointVisible(point, in: window)
        else { throw Failure.targetNotVisible }
    }

    private static func pointVisible(_ point: CGPoint, in window: DiveCore.Window) -> Bool {
        guard let hit = hitElement(at: point), let target = axWindow(for: window) else { return false }
        var hitPID = pid_t()
        guard AXUIElementGetPid(hit, &hitPID) == .success, hitPID == window.pid else { return false }
        if let owner = copyElementAttribute(hit, kAXWindowAttribute) {
            return CFEqual(owner, target)
        }
        return isSameOrDescendant(hit, of: target)
    }

    nonisolated private static func hitElement(at point: CGPoint) -> AXUIElement? {
        let system = AXUIElementCreateSystemWide()
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        return hit
    }

    nonisolated private static func isSameOrDescendant(_ element: AXUIElement, of ancestor: AXUIElement) -> Bool {
        var current: AXUIElement? = element
        for _ in 0..<16 {
            guard let element = current else { return false }
            if CFEqual(element, ancestor) { return true }
            current = copyElementAttribute(element, kAXParentAttribute)
        }
        return false
    }

    private static func isOnScreen(_ point: CGPoint) -> Bool {
        guard let primary = NSScreen.screens.first else { return false }
        return NSScreen.screens.contains { screen in
            let quartz = CGRect(x: screen.frame.minX,
                                y: primary.frame.height - screen.frame.maxY,
                                width: screen.frame.width,
                                height: screen.frame.height)
            return quartz.contains(point)
        }
    }
}
