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

/// Physical mouse movement displays a control hint; the dedicated Pause key
/// immediately pauses AI and returns the user's cursor. Esc exits.
enum UserTakeover {
    @MainActor static var paused = false
    @MainActor static var guideMode = false
    @MainActor private(set) static var pauseGeneration = 0
    @MainActor static var cancelPlanning: (() -> Void)?
    @MainActor static var state: ControlSessionState = .idle
    @MainActor private static var lockedPointer: CGPoint?

    @MainActor static func begin(isGuideMode: Bool = false) {
        TakeoverObserver.shared.reset()
        activate(isGuideMode: isGuideMode)
    }

    @MainActor private static func activate(isGuideMode: Bool) {
        paused = false
        guideMode = isGuideMode
        state = .active
        lockedPointer = isGuideMode ? nil : CGEvent(source: nil)?.location
        ScreenEdgeGlowController.shared.showActive(on: (CGEvent(source: nil)?.location).flatMap { ScreenGeometry.screen(containing: $0) })
        if !isGuideMode {
            SystemCursorGuard.hide()
            if let lockedPointer { AgentCursorOverlay.shared.move(to: lockedPointer) }
        }
    }

    @MainActor static func pause() {
        guard state.locksInput(guideMode: guideMode) else { return }
        pauseGeneration &+= 1
        cancelPlanning?()
        paused = true
        state = .paused
        lockedPointer = nil
        SystemCursorGuard.restore()
        AgentCursorOverlay.shared.hide()
        ScreenEdgeGlowController.shared.showPaused()
        TakeoverObserver.shared.start()
    }

    @MainActor static func resume() {
        guard state == .paused else { return }
        TakeoverObserver.shared.stop()
        activate(isGuideMode: false)
    }

    @MainActor static func end() {
        paused = false
        cancelPlanning = nil
        guideMode = false
        state = .idle
        lockedPointer = nil
        TakeoverObserver.shared.reset()
        SystemCursorGuard.restore()
        AgentCursorOverlay.shared.hide()
        ScreenEdgeGlowController.shared.hide()
    }

    @MainActor static func notePointer(_ point: CGPoint) {
        guard state == .active, !guideMode else { return }
        lockedPointer = point
    }

    @MainActor static func restorePinnedPointer() {
        guard state == .active, !guideMode, let pinned = lockedPointer else { return }
        if let live = CGEvent(source: nil)?.location,
           hypot(live.x - pinned.x, live.y - pinned.y) > 1 {
            _ = CGWarpMouseCursorPosition(pinned)
        }
    }

    @MainActor static func waitWhilePaused() async throws {
        while paused {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
    }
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
                return Desktop.screenPermissionMessage()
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

    nonisolated(unsafe) private static var requestedScreenPermission = false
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
        var candidates = [DiveCore.Window]()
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
            if candidates.isEmpty, !skippedBadge, window == streamBadge {
                skippedBadge = true
                continue
            }
            if skippedBadge {
                let app = AXUIElementCreateApplication(pid)
                guard let focused = copyElementAttribute(app, kAXFocusedWindowAttribute),
                      let target = axWindow(for: window), CFEqual(focused, target)
                else { throw Failure.windowChanged }
            }
            candidates.append(window)
            if skippedBadge { return window }
        }
        guard let first = candidates.first else { throw Failure.noWindow }
        // ScreenCaptureKit may insert a small layer-0 capture badge. It is
        // not the focused app window, and must never become a click target.
        if let other = candidates.dropFirst().first(where: { first.resemblesCaptureBadge(on: $0) }),
           let focused = copyElementAttribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
           let target = axWindow(for: other), CFEqual(focused, target) {
            return other
        }
        return first
    }

    static func labels(in window: DiveCore.Window, recognition: Recognition = Recognition(),
                       mode: RecognitionMode = .accurate,
                       onAccessibility: (([DiveCore.Label]) -> Void)? = nil) async throws -> [DiveCore.Label] {
        let timing = Timings()
        try validate(window)
        async let accessible = Task.detached(priority: .userInitiated) {
            axLabels(in: window)
        }.value
        let accessibleLabels = await accessible
        if !accessibleLabels.isEmpty, let onAccessibility {
            onAccessibility(DiveCore.Label.merge([], accessibleLabels))
        }
        // Accessibility can already see the controls. Do not re-prompt for
        // Screen Recording, and do not fail the command, just because OCR is unavailable.
        guard CGPreflightScreenCaptureAccess() else {
            if accessibleLabels.isEmpty {
                requestScreenPermissionOnce()
                throw Failure.screenPermission
            }
            return DiveCore.Label.merge([], accessibleLabels)
        }
        async let recognized = recognition.read(try await capture(window), in: window, mode: mode)
        timing.record("accessibility")
        try Task.checkCancellation()
        do {
            let merged = DiveCore.Label.merge(try await recognized, accessibleLabels)
            try Task.checkCancellation()
            timing.record("labels")
            return merged
        } catch {
            try Task.checkCancellation()
            try validate(window)
            guard !accessibleLabels.isEmpty else { throw error }
            // A transient capture failure must not discard verified native controls.
            return DiveCore.Label.merge([], accessibleLabels)
        }
    }

    static func semanticLabels(in window: DiveCore.Window) async throws -> [DiveCore.Label] {
        try validate(window)
        try ensureAccessibility()
        return await Task.detached(priority: .userInitiated) {
            axLabels(in: window, controlsOnly: false)
        }.value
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
        let waitedForUser = UserTakeover.paused
        try await UserTakeover.waitWhilePaused()
        try validate(window, streamBadge: streamBadge)
        try ensureAccessibility()
        if waitedForUser, case .click(let label) = action {
            let live = try await controls(in: window)
            guard live.contains(where: { normalize($0.text) == normalize(label.text) }) else {
                throw Failure.targetNotVisible
            }
        }
        switch action {
        case .click(let label):
            try validate(window, requireExactBounds: true, streamBadge: streamBadge)
            try await click(label, in: window, streamBadge: streamBadge)
        case .scroll(let up, let lines):
            try scroll(up: up, lines: lines, in: window)
        case .type(let text):
            try await type(text, in: window, editor: editor)
        case .typeIn(let label, let text, let submit):
            try await click(label, in: window, streamBadge: streamBadge)
            await pause(35)
            try await UserTakeover.waitWhilePaused()
            try validate(window, streamBadge: streamBadge)
            guard editableFocusMatches(label, in: window) else { throw Failure.noEditableFocus }
            try await type(text, in: window, editor: editor)
            if submit {
                try await UserTakeover.waitWhilePaused()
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

    private static func validate(_ window: DiveCore.Window, requireExactBounds: Bool = false,
                                 streamBadge: DiveCore.Window? = nil) throws {
        // Query the target window directly. Only require exact pixel bounds right before
        // dispatching a manually previewed click; normal window resizes/scrolls must not abort.
        guard let front = try? current(streamBadge: streamBadge),
              front.pid == window.pid, front.id == window.id else {
            throw Failure.windowChanged
        }
        let options: CGWindowListOption = [.optionIncludingWindow, .excludeDesktopElements]
        guard let entries = CGWindowListCopyWindowInfo(options, window.id) as? [[String: Any]],
              let entry = entries.first,
              number(entry[kCGWindowOwnerPID as String])?.int32Value == window.pid,
              number(entry[kCGWindowLayer as String])?.int32Value == 0,
              (number(entry[kCGWindowAlpha as String])?.doubleValue ?? 1) > 0,
              let boundsDictionary = entry[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsDictionary)
        else { throw Failure.windowChanged }
        if requireExactBounds, bounds != window.bounds {
            throw Failure.windowChanged
        }
    }

    static func installedAppNames() -> [String] {
        installedApplications().map(\.name)
    }

    static func sendShortcutString(_ rawKeys: String, in window: DiveCore.Window) async throws {
        try await UserTakeover.waitWhilePaused()
        let lower = rawKeys.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: " ", with: "")
        switch lower {
        case "enter", "return": try await perform(.key(.return), in: window)
        case "tab": try await perform(.key(.tab), in: window)
        case "esc", "escape": try await perform(.key(.escape), in: window)
        case "space": try await perform(.key(.space), in: window)
        case "up", "arrowup": try await perform(.key(.up), in: window)
        case "down", "arrowdown": try await perform(.key(.down), in: window)
        case "left", "arrowleft": try await perform(.key(.left), in: window)
        case "right", "arrowright": try await perform(.key(.right), in: window)
        case "cmd+a", "command+a": try await perform(.shortcut(.commandA), in: window)
        case "cmd+c", "command+c": try await perform(.shortcut(.commandC), in: window)
        case "cmd+v", "command+v": try await perform(.shortcut(.commandV), in: window)
        case "cmd+x", "command+x": try await perform(.shortcut(.commandX), in: window)
        case "cmd+z", "command+z": try await perform(.shortcut(.commandZ), in: window)
        case "cmd+shift+z", "command+shift+z": try await perform(.shortcut(.commandShiftZ), in: window)
        case "cmd+f", "command+f": try await perform(.shortcut(.commandF), in: window)
        case "cmd+s", "command+s": try await perform(.shortcut(.commandS), in: window)
        case "cmd+n", "command+n": try await perform(.shortcut(.commandN), in: window)
        case "cmd+o", "command+o": try await perform(.shortcut(.commandO), in: window)
        case "cmd+t", "command+t": try await perform(.shortcut(.commandT), in: window)
        case "cmd+r", "command+r": try await perform(.shortcut(.commandR), in: window)
        case "cmd+[", "command+[": try await perform(.shortcut(.commandLeftBracket), in: window)
        case "cmd+]", "command+]": try await perform(.shortcut(.commandRightBracket), in: window)
        case "cmd+l", "command+l":
            try validate(window)
            try ensureAccessibility()
            guard !secureInputFocused(in: window.pid) else { throw Failure.secureInputFocused }
            let source = CGEventSource(stateID: .combinedSessionState)
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 37, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 37, keyDown: false) {
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.postTagged(tap: .cghidEventTap)
                await pause(8)
                up.postTagged(tap: .cghidEventTap)
            }
        case "cmd+w", "command+w":
            try validate(window)
            try ensureAccessibility()
            guard !secureInputFocused(in: window.pid) else { throw Failure.secureInputFocused }
            let source = CGEventSource(stateID: .combinedSessionState)
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 13, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 13, keyDown: false) {
                down.flags = .maskCommand
                up.flags = .maskCommand
                down.postTagged(tap: .cghidEventTap)
                await pause(8)
                up.postTagged(tap: .cghidEventTap)
            }
        default:
            throw Failure.invalidText
        }
    }

    private static func number(_ value: Any?) -> NSNumber? {
        value as? NSNumber
    }

    nonisolated static func screenPermissionMessage() -> String {
        if requestedScreenPermission || UserDefaults.standard.bool(forKey: screenRequestKey) {
            return "Screen Recording is already listed in System Settings, but this BlinkDive build cannot use it. Quit BlinkDive, remove and re-add this BlinkDive.app in Screen Recording, then open it again."
        }
        return "Allow BlinkDive to record this screen in System Settings, then quit and reopen BlinkDive."
    }

    nonisolated private static let screenRequestKey = "BlinkDiveDidRequestScreenCapture"

    static func requestScreenPermissionOnce() {
        guard !requestedScreenPermission else { return }
        requestedScreenPermission = true
        guard !CGPreflightScreenCaptureAccess() else { return }
        // A previous launch already asked. Asking again only repeats the system
        // sheet when an ad-hoc rebuild changed the code signature.
        if UserDefaults.standard.bool(forKey: screenRequestKey) { return }
        UserDefaults.standard.set(true, forKey: screenRequestKey)
        _ = CGRequestScreenCaptureAccess()
    }

    /// A read-only accessibility probe does not imply permission to control input.
    nonisolated static func isAccessibilityTrusted() -> Bool {
        AXIsProcessTrusted() && CGPreflightPostEventAccess()
    }

    nonisolated private static func canReadAccessibility() -> Bool {
        if AXIsProcessTrusted() { return true }
        var focusedApp: CFTypeRef?
        let systemWide = AXUIElementCreateSystemWide()
        return AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &focusedApp) == .success
            && focusedApp != nil
    }

    nonisolated static func isScreenRecordingTrusted() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    static func relaunchApp() {
        let appURL = Bundle.main.bundleURL
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-n", appURL.path]
        try? proc.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            NSApp.terminate(nil)
        }
    }

    private static func ensureAccessibility() throws {
        guard !isAccessibilityTrusted() else { return }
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

    static func captureFrame(in window: DiveCore.Window, maxDimension: Int = 1024) async throws -> CGImage {
        try await capture(window, maxDimension: maxDimension)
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

    nonisolated static func pauseLabels(in window: DiveCore.Window) -> [String] {
        axLabels(in: window, controlsOnly: true, observingPause: true)
            .filter { $0.actionRole != nil }.prefix(32).map(\.text)
    }

    nonisolated private static func axLabels(in window: DiveCore.Window,
                                             controlsOnly: Bool = false, observingPause: Bool = false) -> [DiveCore.Label] {
        guard canReadAccessibility(), let target = axWindow(for: window) else { return [] }
        AXUIElementSetMessagingTimeout(target, 0.35)
        AXUIElementSetMessagingTimeout(AXUIElementCreateApplication(window.pid), 0.35)
        var labels = [DiveCore.Label]()
        var budget = 1600
        var visited = Set<AXUIElement>()
        collectAXLabels(target, window: window, controlsOnly: controlsOnly, observingPause: observingPause,
                        depth: 0, budget: &budget, visited: &visited, labels: &labels)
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
                                                    window: DiveCore.Window, controlsOnly: Bool, observingPause: Bool, depth: Int,
                                                    budget: inout Int, visited: inout Set<AXUIElement>, labels: inout [DiveCore.Label]) {
        guard !Task.isCancelled, depth <= 13, budget > 0, labels.count < 700,
              visited.insert(element).inserted else { return }
        budget -= 1
        let elementRole: String? = copyAttribute(element, kAXRoleAttribute)
        if observingPause {
            // Skip the whole subtree, including reveal buttons and editable descendants.
            guard let elementRole, !["AXSecureTextField", "AXTextField", "AXTextArea", "AXComboBox"].contains(elementRole),
                  boolAttribute(element, "AXEditable") != true else { return }
        }
        let actionRoles: Set<String> = [
            "AXButton", "AXLink", "AXRadioButton", "AXCheckBox",
            "AXMenuButton", "AXPopUpButton", "AXTab"
        ]
        let textRoles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea"]
        // Named tracking needs only controls. Keep walking children of every role.
        if let role = elementRole,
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
                    if let text = search ? "Search" : labelText(element, includeValue: !observingPause && role == "AXStaticText", maxLength: role == "AXStaticText" ? 4096 : 120) {
                        let enabled = boolAttribute(element, kAXEnabledAttribute) == true
                        let actionRole = (actionRoles.contains(role) || search) && enabled ? role : nil
                        let focused = boolAttribute(element, kAXFocusedAttribute)
                        let local = visible.offsetBy(dx: -window.bounds.minX, dy: -window.bounds.minY)
                        let supportsCheck = actionRole == "AXCheckBox" || actionRole == "AXRadioButton"
                        let checked = supportsCheck && !observingPause ? checkState(element) : nil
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
            collectAXLabels(child, window: window, controlsOnly: controlsOnly, observingPause: observingPause,
                            depth: depth + 1, budget: &budget, visited: &visited, labels: &labels)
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

    nonisolated private static func labelText(_ element: AXUIElement, includeValue: Bool = true, maxLength: Int = 120) -> String? {
        let keys = includeValue ? [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute]
                                : [kAXTitleAttribute, kAXDescriptionAttribute]
        for key in keys {
            guard let value: String = copyAttribute(element, key) else { continue }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty && text.count <= maxLength { return text }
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
        // For a named, enabled native control, AXPress avoids pointer injection
        // issues in virtual machines. A failed or timed-out press is never retried
        // by mouse because the first action may already have taken effect.
        if let role = label.actionRole, ["AXButton", "AXLink", "AXRadioButton", "AXCheckBox", "AXTab"].contains(role) {
            try validate(window, requireExactBounds: true, streamBadge: streamBadge)
            try ensureActionPoint(center, in: window)
            if let element = matchingPressControl(at: center, label: label, in: window) {
                try await UserTakeover.waitWhilePaused()
                try validate(window, requireExactBounds: true, streamBadge: streamBadge)
                try ensureActionPoint(center, in: window)
                guard let fresh = matchingPressControl(at: center, label: label, in: window),
                      CFEqual(element, fresh) else { throw Failure.targetNotVisible }
                try Task.checkCancellation()
                AXUIElementSetMessagingTimeout(fresh, 0.35)
                let result = AXUIElementPerformAction(fresh, kAXPressAction as CFString)
                guard result == .success else { throw Failure.targetNotVisible }
                if UserTakeover.state == .active {
                    AgentCursorOverlay.shared.move(to: center, ripple: true)
                }
                return
            }
        }
        try await clickAt(center, in: window, streamBadge: streamBadge)
    }

    private static func matchingPressControl(at center: CGPoint, label: DiveCore.Label,
                                             in window: DiveCore.Window) -> AXUIElement? {
        guard let root = axWindow(for: window) else { return nil }
        var current = hitElement(at: center)
        var found: AXUIElement?
        for _ in 0..<16 {
            guard let element = current, !CFEqual(element, root) else { break }
            let role: String? = copyAttribute(element, kAXRoleAttribute)
            if role == label.actionRole,
               boolAttribute(element, kAXEnabledAttribute) == true,
               let text = labelText(element, includeValue: false),
               normalize(text) == normalize(label.text),
               isSameOrDescendant(element, of: root) {
                var actions: CFArray?
                if AXUIElementCopyActionNames(element, &actions) == .success,
                   (actions as? [String])?.contains(kAXPressAction as String) == true {
                    // Nested distinct controls are ambiguous, even with the same label.
                    guard found == nil else { return nil }
                    found = element
                }
            }
            current = copyElementAttribute(element, kAXParentAttribute)
        }
        return found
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
        guard let source = CGEventSource(stateID: .combinedSessionState) else { throw Failure.targetNotVisible }
        let before = CGEvent(source: nil)?.location
        try await glidePointer(to: center, from: before, source: source)
        try await Task.sleep(for: .milliseconds(4))
        try await UserTakeover.waitWhilePaused()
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
            if clickIndex > 1 {
                try await UserTakeover.waitWhilePaused()
                try validate(window, requireExactBounds: true, streamBadge: streamBadge)
                try ensureActionPoint(center, in: window)
            }
            guard let down = CGEvent(mouseEventSource: source, mouseType: downType,
                                     mouseCursorPosition: center, mouseButton: button),
                  let up = CGEvent(mouseEventSource: source, mouseType: upType,
                                   mouseCursorPosition: center, mouseButton: button)
            else { throw Failure.targetNotVisible }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(clickIndex))
            if UserTakeover.state == .active { AgentCursorOverlay.shared.move(to: center, ripple: true) }
            down.postTagged(tap: .cghidEventTap)
            let pressed = ProcessInfo.processInfo.systemUptime
            // Once the button is down, always release it, including on cancellation.
            defer { up.postTagged(tap: .cghidEventTap) }
            await pause(6)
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
        UserTakeover.notePointer(start)
        move.postTagged(tap: .cghidEventTap)
        try await Task.sleep(for: .milliseconds(4))
        try await UserTakeover.waitWhilePaused()
        if let now = CGEvent(source: nil)?.location, let before {
            let atTarget = hypot(now.x - start.x, now.y - start.y) <= 3
            let unmoved = hypot(now.x - before.x, now.y - before.y) <= 3
            if !atTarget && !unmoved { throw Failure.pointerMoved }
        }
        try validate(window, streamBadge: streamBadge)
        try ensureActionPoint(start, in: window)
        try Task.checkCancellation()
        let generation = UserTakeover.pauseGeneration
        down.postTagged(tap: .cghidEventTap)
        // Release at the last delivered point, never jump to the end of an interrupted drag.
        up.location = start
        defer { up.postTagged(tap: .cghidEventTap) }
        await pause(8)
        for event in dragEvents {
            try Task.checkCancellation()
            guard generation == UserTakeover.pauseGeneration else { throw Failure.pointerMoved }
            UserTakeover.notePointer(event.location)
            up.location = event.location
            if UserTakeover.state == .active { AgentCursorOverlay.shared.move(to: event.location) }
            event.postTagged(tap: .cghidEventTap)
            await pause(11)
        }
        UserTakeover.notePointer(end)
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

    /// Resolves an app name, common alias (EN/ZH-CN/ZH-TW, singular/plural like "Setting" -> "System Settings"),
    /// installed app bundle, or running app. Works with zero open windows.
    static func resolveApplication(named rawName: String) -> (name: String, url: URL)? {
        var cleaned = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?。！？"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("the ") {
            cleaned = String(cleaned.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for suffix in [" application", " app", "应用", "應用", "软件", "軟體", "程序", "程式"] {
            if cleaned.lowercased().hasSuffix(suffix), cleaned.count > suffix.count {
                cleaned = String(cleaned.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        guard !cleaned.isEmpty, ApplicationMatch.validRequest(cleaned) else { return nil }
        let lower = cleaned.lowercased()
        guard lower != "blinkdive" else { return nil }

        let installed = installedApplications()
        let names = installed.map(\.name)

        var candidates = [String]()
        if let mapped = appAliases[lower] { candidates.append(mapped) }
        candidates.append(cleaned)
        if lower == "setting" || lower == "settings" || lower == "system settings" || lower == "preferences" ||
            lower == "设置" || lower == "設定" || lower == "系统设置" || lower == "系統設定" {
            candidates.append("System Settings")
            candidates.append("System Preferences")
        }
        if !lower.hasSuffix("s") { candidates.append(cleaned + "s") }
        else if cleaned.count > 2 { candidates.append(String(cleaned.dropLast())) }

        for candidate in candidates {
            if let match = ApplicationMatch.exactMatch(candidate, in: names),
               let entry = installed.first(where: { $0.name == match }) {
                return entry
            }
        }

        // Fallback: match any currently running regular app by localizedName
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            guard let locName = running.localizedName, let bundleURL = running.bundleURL else { continue }
            if locName.lowercased() == lower ||
                candidates.contains(where: { locName.lowercased() == $0.lowercased() }) {
                return (locName, bundleURL)
            }
        }
        return nil
    }

    static func openAddressDirect(_ address: String) throws -> String {
        guard let components = URLComponents(string: address),
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.host?.isEmpty == false, components.user == nil, components.password == nil,
              let url = components.url, address.utf16.count <= 2048
        else { throw Failure.invalidText }
        guard NSWorkspace.shared.open(url) else { throw Failure.targetNotVisible }
        return "Requested browser navigation to \(url.absoluteString). Destination not yet verified."
    }

    private static func openAddress(_ address: String, in window: DiveCore.Window) throws {
        _ = try openAddressDirect(address)
    }

    private static func openApplication(named name: String, in window: DiveCore.Window) async throws {
        _ = try await launchApplication(named: name, url: nil)
    }

    private static func installedApplications() -> [(name: String, url: URL)] {
        let manager = FileManager.default
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications", isDirectory: true)
        ]
        var found = [String: URL]()
        let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        if manager.fileExists(atPath: finderURL.path) { found["Finder"] = finderURL }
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
            try await UserTakeover.waitWhilePaused()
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

    /// Moves pointer smoothly according to the 3-tier ActionSpeed (deliberate / balanced / fast),
    /// animating the plump rounded AI cursor overlay alongside the real pointer.
    private static func glidePointer(to center: CGPoint, from start: CGPoint?, source: CGEventSource) async throws {
        let origin = start ?? center
        let speed = AppPreferencesStore().actionSpeed
        let steps = max(1, speed.pointerSteps)
        let delayMs = speed.stepDelayMilliseconds
        for step in 1...steps {
            try Task.checkCancellation()
            try await UserTakeover.waitWhilePaused()
            let progress = CGFloat(step) / CGFloat(steps)
            let point = CGPoint(x: origin.x + (center.x - origin.x) * progress,
                                y: origin.y + (center.y - origin.y) * progress)
            guard let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                     mouseCursorPosition: point, mouseButton: .left)
            else { throw Failure.targetNotVisible }
            move.postTagged(tap: .cghidEventTap)
            UserTakeover.notePointer(point)
            if UserTakeover.state == .active { AgentCursorOverlay.shared.move(to: point) }
            if delayMs > 0 { await pause(delayMs) }
        }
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
        ScreenGeometry.screen(containing: point) != nil
    }

    // MARK: - MCP Multi-Window, Launch, Set-of-Mark & Verification Helpers

    struct WindowInfo: Sendable {
        let windowId: UInt32
        let pid: Int32
        let app: String
        let title: String
        let bounds: CGRect
        let isFrontmost: Bool
        let display: Int?
        var window: DiveCore.Window { DiveCore.Window(pid: pid, id: windowId, bounds: bounds) }

        func toJSON() -> [String: Any] {
            [
                "windowId": Int(windowId),
                "pid": Int(pid),
                "app": app,
                "title": title,
                "isFrontmost": isFrontmost,
                "display": display.map { $0 as Any } ?? NSNull(),
                "bounds": [
                    "x": Int(bounds.origin.x.rounded()),
                    "y": Int(bounds.origin.y.rounded()),
                    "width": Int(bounds.size.width.rounded()),
                    "height": Int(bounds.size.height.rounded())
                ]
            ]
        }
    }

    private static let appAliases: [String: String] = [
        "chrome": "Google Chrome",
        "google chrome": "Google Chrome",
        "谷歌浏览器": "Google Chrome",
        "谷歌瀏覽器": "Google Chrome",
        "浏览器": "Safari",
        "瀏覽器": "Safari",
        "safari": "Safari",
        "map": "Maps",
        "maps": "Maps",
        "apple maps": "Maps",
        "地图": "Maps",
        "地圖": "Maps",
        "edge": "Microsoft Edge",
        "microsoft edge": "Microsoft Edge",
        "firefox": "Firefox",
        "火狐": "Firefox",
        "arc": "Arc",
        "brave": "Brave Browser",
        "notes": "Notes",
        "note": "Notes",
        "备忘录": "Notes",
        "備忘錄": "Notes",
        "记事本": "TextEdit",
        "記事本": "TextEdit",
        "textedit": "TextEdit",
        "terminal": "Terminal",
        "终端": "Terminal",
        "終端機": "Terminal",
        "iterm": "iTerm",
        "iterm2": "iTerm",
        "finder": "Finder",
        "访达": "Finder",
        "訪達": "Finder",
        "文件": "Finder",
        "setting": "System Settings",
        "settings": "System Settings",
        "system setting": "System Settings",
        "system settings": "System Settings",
        "system preferences": "System Settings",
        "preferences": "System Settings",
        "设置": "System Settings",
        "設定": "System Settings",
        "系统设置": "System Settings",
        "系統設定": "System Settings",
        "偏好设置": "System Settings",
        "偏好設定": "System Settings",
        "calc": "Calculator",
        "calculator": "Calculator",
        "计算器": "Calculator",
        "計算機": "Calculator",
        "calendar": "Calendar",
        "日历": "Calendar",
        "日曆": "Calendar",
        "mail": "Mail",
        "邮件": "Mail",
        "郵件": "Mail",
        "messages": "Messages",
        "message": "Messages",
        "信息": "Messages",
        "訊息": "Messages",
        "music": "Music",
        "音乐": "Music",
        "音樂": "Music",
        "photos": "Photos",
        "photo": "Photos",
        "照片": "Photos",
        "app store": "App Store",
        "store": "App Store",
        "应用商店": "App Store",
        "商店": "App Store",
        "activity monitor": "Activity Monitor",
        "活动监视器": "Activity Monitor",
        "活動監視器": "Activity Monitor",
        "preview": "Preview",
        "预览": "Preview",
        "預覽程式": "Preview",
        "vscode": "Visual Studio Code",
        "vs code": "Visual Studio Code",
        "code": "Visual Studio Code",
        "cursor": "Cursor",
        "xcode": "Xcode",
        "wechat": "WeChat",
        "微信": "WeChat",
        "qq": "QQ",
        "feishu": "Lark",
        "飞书": "Lark",
        "dingtalk": "DingTalk",
        "钉钉": "DingTalk",
        "telegram": "Telegram",
        "discord": "Discord",
        "slack": "Slack",
        "spotify": "Spotify",
        "notion": "Notion",
        "obsidian": "Obsidian",
        "zoom": "zoom.us"
    ]

    /// Search in the front app after a launch. Maps uses its URL scheme so the
    /// query still runs when Accessibility is unavailable; other apps type into
    /// a search field when one can be focused.
    static func searchInFrontApp(query rawQuery: String, window: DiveCore.Window?) async throws -> String {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.utf16.count <= 200,
              query.rangeOfCharacter(from: .controlCharacters) == nil
        else { throw Failure.invalidText }

        let owner = window.flatMap { NSRunningApplication(processIdentifier: $0.pid) }
            ?? NSWorkspace.shared.frontmostApplication
        let bundle = owner?.bundleIdentifier ?? ""
        let appName = (owner?.localizedName ?? "").lowercased()
        if bundle == "com.apple.Maps" || appName == "maps" {
            var components = URLComponents()
            components.scheme = "maps"
            components.queryItems = [URLQueryItem(name: "q", value: query)]
            guard let url = components.url, NSWorkspace.shared.open(url) else {
                throw Failure.targetNotVisible
            }
            await pause(900)
            return "Searched Maps for \(query)."
        }

        guard isAccessibilityTrusted() else { throw Failure.accessibilityPermission }
        guard let target = window ?? (try? current()) else { throw Failure.noWindow }
        if let app = NSRunningApplication(processIdentifier: target.pid) {
            app.activate(options: [.activateAllWindows])
            await pause(180)
        }
        let labels = try await controls(in: target)
        let searchField = labels.first(where: { label in
            let text = label.text.lowercased()
            return label.isEditableTarget && (text.contains("search") || text == "search")
        }) ?? labels.first(where: { $0.isEditableTarget && $0.text.lowercased().contains("search") })
        if let searchField {
            try await perform(.click(searchField), in: target)
            await pause(80)
            try await perform(.type(query), in: target)
            try await perform(.key(.return), in: target)
            return "Searched for \(query)."
        }
        try await perform(.shortcut(.commandF), in: target)
        await pause(120)
        try await perform(.type(query), in: target)
        try await perform(.key(.return), in: target)
        return "Searched for \(query)."
    }

    static func listExternalWindows() -> [WindowInfo] {
        let ownPID = Int32(ProcessInfo.processInfo.processIdentifier)
        let front = try? current()
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let entries = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result = [WindowInfo]()
        for entry in entries {
            guard let pid = number(entry[kCGWindowOwnerPID as String])?.int32Value,
                  pid != ownPID,
                  let id = number(entry[kCGWindowNumber as String])?.uint32Value,
                  number(entry[kCGWindowLayer as String])?.int32Value == 0,
                  (number(entry[kCGWindowAlpha as String])?.doubleValue ?? 1) > 0,
                  let boundsDictionary = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDictionary),
                  bounds.width >= 40, bounds.height >= 40
            else { continue }
            let ownerName = (entry[kCGWindowOwnerName as String] as? String)
                ?? NSRunningApplication(processIdentifier: pid)?.localizedName
                ?? "Unknown"
            if ownerName.lowercased().contains("blinkdive") { continue }
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            result.append(WindowInfo(
                windowId: id,
                pid: pid,
                app: ownerName,
                title: title,
                bounds: bounds,
                isFrontmost: pid == front?.pid && id == front?.id,
                display: ScreenGeometry.number(for: bounds)
            ))
        }
        return result
    }

    static func resolveWindow(windowId: UInt32) -> WindowInfo? {
        listExternalWindows().first(where: { $0.windowId == windowId })
    }

    static func activateWindow(windowId: UInt32) async throws -> WindowInfo {
        try await UserTakeover.waitWhilePaused()
        guard let target = resolveWindow(windowId: windowId) else {
            throw Failure.windowUnavailable
        }
        guard let app = NSRunningApplication(processIdentifier: target.pid) else {
            throw Failure.windowUnavailable
        }
        app.activate()
        if let element = axWindow(for: target.window) {
            AXUIElementSetMessagingTimeout(element, 0.35)
            _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }
        // Activation alone brings an application forward, not necessarily the
        // requested window (particularly when it has windows on two monitors).
        for _ in 0..<12 {
            try Task.checkCancellation()
            if let current = try? current(), current.id == target.windowId, current.pid == target.pid,
               let live = resolveWindow(windowId: windowId), live.pid == target.pid {
                return live
            }
            await pause(50)
        }
        throw Failure.windowChanged
    }

    static func launchApplication(named rawName: String, url rawURL: String? = nil) async throws -> String {
        try await UserTakeover.waitWhilePaused()
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawURL, !rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let urlText = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let components = URLComponents(string: urlText),
                  ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
                  components.host?.isEmpty == false,
                  components.user == nil, components.password == nil,
                  let url = components.url else {
                throw Failure.invalidText
            }
            if !trimmed.isEmpty {
                guard let resolved = resolveApplication(named: trimmed), BrowserMatch.isBrowser(resolved.name)
                else { throw Failure.invalidText }
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: resolved.url, configuration: config)
                return "Requested navigation in \(resolved.name). Destination not yet verified."
            }
            guard NSWorkspace.shared.open(url) else { throw Failure.targetNotVisible }
            return "Requested browser navigation to \(url.absoluteString). Destination not yet verified."
        }

        if let resolved = resolveApplication(named: trimmed) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            _ = try await NSWorkspace.shared.openApplication(at: resolved.url, configuration: config)
            await pause(320)
            return "Opened \(resolved.name)."
        }

        // Fallback URL scheme for System Settings if .app bundle lookup didn't find it
        let lower = trimmed.lowercased()
        if ["setting", "settings", "system settings", "system preferences", "设置", "設定"].contains(lower),
           let prefsURL = URL(string: "x-apple.systempreferences:"),
           NSWorkspace.shared.open(prefsURL) {
            await pause(320)
            return "Opened System Settings."
        }
        throw Failure.targetNotVisible
    }

    static func launchAndWaitForWindow(named rawName: String, timeoutSeconds: Double = 4.5) async throws -> (message: String, window: DiveCore.Window?) {
        let message = try await launchApplication(named: rawName, url: nil)
        let resolvedName = resolveApplication(named: rawName)?.name.lowercased()
            ?? rawName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let deadline = ProcessInfo.processInfo.systemUptime + timeoutSeconds
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            if UserTakeover.paused {
                try await UserTakeover.waitWhilePaused()
                return (message, try? Desktop.current())
            }
            if let current = try? Desktop.current() {
                let owner = NSRunningApplication(processIdentifier: current.pid)?.localizedName?.lowercased() ?? ""
                if !owner.isEmpty && (owner.contains(resolvedName) || resolvedName.contains(owner)) {
                    return (message, current)
                }
            }
            if let matching = listExternalWindows().first(where: {
                let a = $0.app.lowercased()
                return a == resolvedName || a.contains(resolvedName) || resolvedName.contains(a)
            }) {
                if let active = try? await activateWindow(windowId: matching.windowId) {
                    return (message, active.window)
                }
            }
            await pause(150)
        }
        return (message, nil)
    }

    static func frameSignature(_ image: CGImage) -> (grid: [UInt8], hash: String) {
        let width = 64
        let height = 36
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        pixels.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let digest = SHA256.hash(data: Data(pixels)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return (pixels, digest)
    }

    static func compareFrames(before: CGImage?, after: CGImage?) -> (changed: Bool, diffPercent: Double, beforeHash: String, afterHash: String) {
        guard let before, let after else {
            return (false, 0, before.map { frameSignature($0).hash } ?? "", after.map { frameSignature($0).hash } ?? "")
        }
        let sigA = frameSignature(before)
        let sigB = frameSignature(after)
        var changedCount = 0
        let total = 64 * 36
        for i in 0..<total {
            let base = i * 4
            let dr = abs(Int(sigA.grid[base]) - Int(sigB.grid[base]))
            let dg = abs(Int(sigA.grid[base + 1]) - Int(sigB.grid[base + 1]))
            let db = abs(Int(sigA.grid[base + 2]) - Int(sigB.grid[base + 2]))
            if (dr + dg + db) > 36 { changedCount += 1 }
        }
        let pct = (Double(changedCount) / Double(total)) * 100.0
        return (changedCount >= 3 || sigA.hash != sigB.hash, (pct * 100).rounded() / 100, sigA.hash, sigB.hash)
    }

    static func captureAnnotatedPNGBase64(in window: DiveCore.Window, labels: [DiveCore.Label], annotated: Bool) async throws -> (base64: String, width: Int, height: Int) {
        let image = try await captureFrame(in: window)
        let width = image.width
        let height = image.height
        let scaleX = window.bounds.width > 0 ? CGFloat(width) / window.bounds.width : 1
        let scaleY = window.bounds.height > 0 ? CGFloat(height) / window.bounds.height : 1

        let finalImage: CGImage
        if annotated && !labels.isEmpty,
           let ctx = CGContext(
               data: nil,
               width: width,
               height: height,
               bitsPerComponent: 8,
               bytesPerRow: 0,
               space: CGColorSpaceCreateDeviceRGB(),
               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
           ) {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)

            let badgeFont = NSFont.boldSystemFont(ofSize: max(11, min(14, CGFloat(height) * 0.018)))
            let accent = NSColor(srgbRed: 0.08, green: 0.89, blue: 0.71, alpha: 0.92)
            let darkBg = NSColor(srgbRed: 0.04, green: 0.08, blue: 0.14, alpha: 0.88)

            for (index, label) in labels.prefix(80).enumerated() {
                let rect = CGRect(
                    x: label.rect.origin.x * scaleX,
                    y: label.rect.origin.y * scaleY,
                    width: max(8, label.rect.width * scaleX),
                    height: max(8, label.rect.height * scaleY)
                )
                ctx.setStrokeColor(accent.cgColor)
                ctx.setLineWidth(1.6)
                ctx.stroke(rect)

                let text = "#\(index + 1)" as NSString
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: badgeFont,
                    .foregroundColor: NSColor.white
                ]
                let size = text.size(withAttributes: attrs)
                let tagRect = CGRect(
                    x: max(0, min(CGFloat(width) - size.width - 8, rect.origin.x)),
                    y: max(0, rect.origin.y - size.height - 2),
                    width: size.width + 6,
                    height: size.height + 2
                )
                ctx.setFillColor(darkBg.cgColor)
                ctx.fill(tagRect)
                text.draw(at: CGPoint(x: tagRect.origin.x + 3, y: tagRect.origin.y + 1), withAttributes: attrs)
            }
            NSGraphicsContext.restoreGraphicsState()
            finalImage = ctx.makeImage() ?? image
        } else {
            finalImage = image
        }

        let bitmap = NSBitmapImageRep(cgImage: finalImage)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Failure.captureFailed
        }
        return (png.base64EncodedString(), width, height)
    }
}
