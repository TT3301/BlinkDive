import AppKit
import DiveCore

/// Autonomous OS-wide desktop agent for macOS:
/// - Runs across ANY app, website, or window transition without ever failing on "Window changed".
/// - Powered by ANY connected AI planner (ChatGPT/Codex, OpenAI, Anthropic, Gemini, Ollama, etc.).
/// - Also provides a general, non-hardcoded compositional offline pipeline for multi-clause requests
///   (e.g. "go to safari and open chatgpt.com", "open notes and type hello") when no AI model is connected.
@MainActor
enum DesktopAgent {
    struct RunResult {
        let succeeded: Bool
        let message: String
        let activeWindow: DiveCore.Window?
        let isReply: Bool
        let isQuestion: Bool

        init(succeeded: Bool, message: String, activeWindow: DiveCore.Window?, isReply: Bool = false, isQuestion: Bool = false) {
            self.succeeded = succeeded
            self.message = message
            self.activeWindow = activeWindow
            self.isReply = isReply
            self.isQuestion = isQuestion
        }
    }

    // MARK: - AI-Driven Autonomous Multi-Step Loop (Zero Hardcoding)

    private static func waitForTakeover(progress: (String) -> Void) async -> (summary: String, count: Int)? {
        if UserTakeover.paused {
            progress("Paused")
            do { try await UserTakeover.waitWhilePaused() }
            catch { return nil }
        }
        let handoff = TakeoverObserver.shared.consumeForPlannerPrompt()
        if !handoff.summary.isEmpty {
            progress(PauseKeyOption.resumedStatus(language: AppPreferencesStore().appLanguage, observedCount: handoff.count))
        }
        return handoff
    }

    static func runAutonomous(
        goal: String,
        planner: Planner,
        guideMode: Bool,
        highlight: (CGRect?) -> Void,
        progress: (String) -> Void,
        maxSteps: Int? = nil,
        previousExchange: String? = nil,
        record: ((String, DiveCore.Window?) -> Void)? = nil
    ) async -> RunResult {
        let profile = ModelRuntimeProfile.resolve(model: planner.model, api: planner.api)
        let stepBudget = maxSteps ?? profile.maxAutonomousSteps
        var history = [String]()
        var activeWindow: DiveCore.Window? = try? Desktop.current()
        let installedApps = Array(Desktop.installedAppNames().prefix(120))
        var loopGuard = ActionLoopGuard()
        var previousFingerprint = ""
        let experience = DesktopExperience.shared
        let finalEvidence = DesktopExperience.finalEvidence(goal)
        var initialEvidence: Bool? = nil
        var evidenceWindow: DiveCore.Window? = nil
        var learned = Set<String>()
        var transitioned = [(DesktopExperience.Observation, Int)]()
        var dispatched = 0

        var step = 1
        while step <= stepBudget {
            if Task.isCancelled {
                return RunResult(succeeded: false, message: "Stopped.", activeWindow: activeWindow)
            }
            guard let handoff = await waitForTakeover(progress: progress) else {
                return RunResult(succeeded: false, message: "Stopped.", activeWindow: activeWindow)
            }
            if !handoff.summary.isEmpty {
                history.append(handoff.summary)
                transitioned.removeAll()
                evidenceWindow = nil
                initialEvidence = nil
                dispatched = 0
            }
            let generation = UserTakeover.pauseGeneration
            progress("Step \(step) · Observing…")

            // Refresh live desktop state (window changes are normal and tracked automatically)
            let openWindows = Desktop.listExternalWindows()
            if let live = try? Desktop.current() {
                activeWindow = live
            } else {
                // Without a live foreground window, the planner may explicitly
                // focus an application, but must not act on a background window.
                activeWindow = nil
            }

            let frontmostApp = activeWindow.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
                ?? NSWorkspace.shared.frontmostApplication?.localizedName
                ?? "Desktop"

            var indexedLabels = [DiveCore.Label]()
            var visualJPEG: Data?
            var visualDigest: Data?
            if let win = activeWindow {
                if planner.api == .laya {
                    if let ax = try? await Desktop.semanticLabels(in: win), !ax.isEmpty {
                        indexedLabels = Array(ax.prefix(120))
                    }
                } else if let ax = try? await Desktop.controls(in: win), !ax.isEmpty {
                    indexedLabels = Array(ax.prefix(80))
                }
                if (indexedLabels.count < 8 || profile.family == .qwenVision), CGPreflightScreenCaptureAccess(),
                   let merged = try? await Desktop.labels(in: win, mode: .fast) {
                    indexedLabels = Array(merged.prefix(80))
                }
                if profile.family == .qwenVision, (planner.api == .chat || planner.api == .ollama),
                   CGPreflightScreenCaptureAccess(), (try? Desktop.current()) == win,
                   let frame = try? await Desktop.captureFrame(in: win, maxDimension: 1600) {
                    visualJPEG = Desktop.videoJPEG(frame, maxDimension: 1600, quality: 0.85)
                    visualDigest = Desktop.bitmapDigest(frame)
                }
                if (try? Desktop.current()) != win { step += 1; continue }
            }

            // A pause invalidates both a partial observation and any action planned from it.
            guard !UserTakeover.paused, generation == UserTakeover.pauseGeneration, !Task.isCancelled else { continue }
            let observation = !guideMode && activeWindow != nil ? experience.observe(goal: goal,
                app: activeWindow.flatMap { Desktop.applicationIdentifier(for: $0) } ?? "",
                scene: activeWindow.flatMap { win in openWindows.first { $0.windowId == win.id }?.title } ?? "",
                candidates: indexedLabels.enumerated().map { index, label in
                    .init(id: index + 1, text: label.text, role: label.actionRole ?? "", checked: label.isChecked)
                }) : nil
            if !guideMode, let finalEvidence, let win = activeWindow, !indexedLabels.isEmpty {
                let visible = indexedLabels.filter { normalize($0.text) == normalize(finalEvidence) }
                let present = visible.count == 1
                if initialEvidence == nil { initialEvidence = present }
                if present && initialEvidence == false && dispatched > 0 {
                    // Confirm in a second fresh observation before rewarding the route.
                    if evidenceWindow == win {
                        for (obs, id) in transitioned { experience.record(obs, id: id, outcome: .verified) }
                        return RunResult(succeeded: true, message: "Verified “\(finalEvidence)”.", activeWindow: win)
                    }
                    evidenceWindow = win
                    step += 1
                    try? await Task.sleep(for: .milliseconds(250))
                    continue
                }
                evidenceWindow = nil
            }
            let priorities = experience.priorities(observation)
            let context = Planner.DesktopAgentContext(
                goal: goal,
                previousExchange: previousExchange,
                frontmostApp: frontmostApp,
                openWindows: openWindows.prefix(20).map {
                    Planner.DesktopWindowSummary(app: $0.app, title: $0.title, isFrontmost: $0.isFrontmost,
                                                 windowId: $0.windowId, display: $0.display)
                },
                installedApps: installedApps,
                controls: indexedLabels.enumerated().sorted {
                    let left = priorities[$0.offset + 1, default: 0]
                    let right = priorities[$1.offset + 1, default: 0]
                    return left == right ? $0.offset < $1.offset : left > right
                }.map { idx, label in
                    let b = activeWindow?.bounds
                    return Planner.DesktopControlSummary(id: idx + 1, text: label.text, role: label.semanticRole ?? label.actionRole,
                                                  selected: label.isChecked,
                                                  x: b.map { max(0, min(1000, Int(label.rect.midX * 1000 / max(1, $0.width)))) },
                                                  y: b.map { max(0, min(1000, Int(label.rect.midY * 1000 / max(1, $0.height)))) })
                },
                history: history + [experience.hint(observation)].compactMap { $0 }
            )

            progress(step == 1 ? "Thinking with \(planner.model)…" : "Step \(step) · Planning with \(planner.model)…")
            let screenshot = visualJPEG
            let planning = Task {
                try await planner.nextDesktopAction(context, screenJPEG: screenshot) { Timings.recordUsage($0) }
            }
            UserTakeover.cancelPlanning = { planning.cancel() }
            let result = await withTaskCancellationHandler {
                await planning.result
            } onCancel: {
                planning.cancel()
            }
            guard !Task.isCancelled else {
                return RunResult(succeeded: false, message: "Stopped.", activeWindow: activeWindow)
            }
            UserTakeover.cancelPlanning = nil
            guard !UserTakeover.paused, generation == UserTakeover.pauseGeneration else { continue }
            let action: Planner.DesktopAgentAction
            switch result {
            case .success(let value): action = value
            case .failure(let error):
                return RunResult(succeeded: false, message: error.localizedDescription, activeWindow: activeWindow)
            }
            defer { step += 1 }
            switch action.action {
            case "reply":
                highlight(nil)
                let replyText = (action.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? action.text!.trimmingCharacters(in: .whitespacesAndNewlines)
                    : "Hi! How can I help you?")
                return RunResult(succeeded: true, message: replyText, activeWindow: activeWindow, isReply: true)

            case "done":
                highlight(nil)
                let summary = (action.summary?.isEmpty == false ? action.summary! : "Done.")
                if !guideMode, finalEvidence != nil {
                    return RunResult(succeeded: false, message: "The requested final state was not independently verified.", activeWindow: activeWindow)
                }
                return RunResult(succeeded: true, message: summary, activeWindow: activeWindow)

            case "ask":
                highlight(nil)
                let q = (action.question?.isEmpty == false ? action.question! : "Need your input to continue.")
                return RunResult(succeeded: false, message: q, activeWindow: activeWindow, isQuestion: true)

            case "launch_app":
                let appName = action.app ?? ""
                guard !appName.isEmpty else {
                    history.append("step \(step): launch_app failed (missing app)")
                    continue
                }
                if guideMode {
                    return RunResult(succeeded: true,
                                     message: "Guide mode: next step is open \(appName)\(action.url.map { " (\($0))" } ?? "").",
                                     activeWindow: activeWindow)
                }
                progress("Opening \(appName)…")
                do {
                    if let site = WebsiteTarget.knownAddress(appName), action.url == nil {
                        guard goal.range(of: appName, options: .caseInsensitive) != nil else {
                            return RunResult(succeeded: false, message: "Unrelated website suggestion was not executed.", activeWindow: activeWindow)
                        }
                        let msg = try Desktop.openAddressDirect(site)
                        try? await Task.sleep(for: .milliseconds(500))
                        activeWindow = (try? Desktop.current()) ?? activeWindow
                        history.append("step \(step): \(msg)")
                        continue
                    }
                    if let url = action.url, !url.isEmpty {
                        let msg = try await Desktop.launchApplication(named: appName, url: normalizeURL(url) ?? url)
                        try? await Task.sleep(for: .milliseconds(550))
                        activeWindow = (try? Desktop.current()) ?? activeWindow
                        history.append("step \(step): \(msg)")
                        dispatched += 1
                        record?("open", activeWindow)
                    } else {
                        let (msg, win) = try await Desktop.launchAndWaitForWindow(named: appName)
                        activeWindow = win ?? activeWindow
                        dispatched += 1
                        record?("open", activeWindow)
                        history.append("step \(step): \(msg)")
                    }
                } catch {
                    history.append("step \(step): launch_app(\(appName)) failed: \(error.localizedDescription)")
                }

            case "open_url":
                guard let rawUrl = action.url, let url = normalizeURL(rawUrl) else {
                    history.append("step \(step): open_url failed (invalid URL)")
                    continue
                }
                if guideMode {
                    return RunResult(succeeded: true, message: "Guide mode: next step is open \(url).", activeWindow: activeWindow)
                }
                progress("Opening \(url)…")
                do {
                    let msg = try Desktop.openAddressDirect(url)
                    try? await Task.sleep(for: .milliseconds(600))
                    activeWindow = (try? Desktop.current()) ?? activeWindow
                    history.append("step \(step): \(msg)")
                } catch {
                    history.append("step \(step): open_url failed: \(error.localizedDescription)")
                }

            case "focus_window":
                let query = (action.app ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let windows = Desktop.listExternalWindows()
                let exactTitles = windows.filter { !query.isEmpty && $0.title.lowercased() == query }
                let exactApps = windows.filter { !query.isEmpty && $0.app.lowercased() == query }
                let partial = windows.filter { !query.isEmpty &&
                    ($0.app.lowercased().contains(query) || $0.title.lowercased().contains(query)) }
                let matches: [Desktop.WindowInfo]
                if query.hasPrefix("window:") {
                    let id = UInt32(query.dropFirst(7))
                    matches = windows.filter { candidate in id == candidate.windowId && openWindows.contains(where: { $0.windowId == candidate.windowId && $0.pid == candidate.pid }) }
                } else {
                    matches = !exactTitles.isEmpty ? exactTitles : (!exactApps.isEmpty ? exactApps : partial)
                }
                if matches.count > 1 {
                    history.append("step \(step): more than one window matches; select an exact window title")
                    continue
                }
                if let win = matches.first {
                    if guideMode {
                        return RunResult(succeeded: true, message: "Guide mode: next step is switch to \(win.app).", activeWindow: activeWindow)
                    }
                    progress("Switching to \(win.app)…")
                    if let focused = try? await Desktop.activateWindow(windowId: win.windowId) {
                        activeWindow = focused.window
                        history.append("step \(step): focused \(win.app)")
                    }
                } else if !query.isEmpty, let resolved = Desktop.resolveApplication(named: action.app!) {
                    if guideMode {
                        return RunResult(succeeded: true, message: "Guide mode: next step is open \(resolved.name).", activeWindow: activeWindow)
                    }
                    let (msg, win) = (try? await Desktop.launchAndWaitForWindow(named: resolved.name)) ?? ("Failed", nil)
                    activeWindow = win ?? activeWindow
                    history.append("step \(step): \(msg)")
                } else {
                    history.append("step \(step): focus_window(\(action.app ?? "")) not found")
                }

            case "click":
                guard let idx = action.id, idx >= 1, idx <= indexedLabels.count, let win = activeWindow else {
                    history.append("step \(step): click(#\(action.id ?? 0)) unavailable")
                    continue
                }
                let targetLabel = indexedLabels[idx - 1]
                let actionKey = "click:\(normalize(targetLabel.text))"
                let wantsClear = goal.range(of: #"(?i)uncheck|turn off|disable|关闭|關閉|取消勾选|取消勾選|关掉|關掉"#, options: .regularExpression) != nil
                if loopGuard.shouldSkipRepeat(actionKey: actionKey, alreadySelected: targetLabel.isChecked == true && !wantsClear) {
                    history.append("step \(step): skipped already-selected or repeated \(targetLabel.text)")
                    if loopGuard.record(actionKey: actionKey, changed: false) {
                        highlight(nil)
                        return RunResult(succeeded: false,
                                         message: "The page stopped changing after selecting “\(targetLabel.text)”. Tell me the next option if you want me to continue.",
                                         activeWindow: activeWindow)
                    }
                    continue
                }
                let screenBox = targetLabel.rect.offsetBy(dx: win.bounds.minX, dy: win.bounds.minY)
                highlight(screenBox)
                if guideMode {
                    return RunResult(succeeded: true,
                                     message: "Guide mode: click “\(targetLabel.text)”.",
                                     activeWindow: activeWindow)
                }
                if AppPreferencesStore.holdsForReview(targetLabel.text) {
                    highlight(nil)
                    return RunResult(succeeded: false, message: "Please confirm “\(targetLabel.text)” manually.",
                                     activeWindow: activeWindow)
                }
                progress("Clicking \(targetLabel.text)…")
                do {
                    guard (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    var fresh = targetLabel
                    if profile.family == .qwenVision {
                        let refreshed = try await Desktop.labels(in: win, mode: .fast)
                        guard case .found(let candidate) = LabelIndex(refreshed).match(targetLabel.text, allowSubstring: false),
                              candidate.actionRole == targetLabel.actionRole,
                              candidate.rect.insetBy(dx: -3, dy: -3).contains(CGPoint(x: targetLabel.rect.midX, y: targetLabel.rect.midY)),
                              candidate.isChecked == targetLabel.isChecked
                        else { throw WorkflowError.expired }
                        fresh = candidate
                    }
                    let before = previousFingerprint.isEmpty ? ActionLoopGuard.fingerprint(indexedLabels) : previousFingerprint
                    let experienceBefore = observation?.identity(for: idx) != nil
                        ? (try? await Desktop.controls(in: win)) : nil
                    guard !Task.isCancelled, generation == UserTakeover.pauseGeneration,
                          !UserTakeover.paused, (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    try await Desktop.perform(.click(fresh), in: win)
                    dispatched += 1
                    try? await Task.sleep(for: .milliseconds(450))
                    highlight(nil)
                    activeWindow = (try? Desktop.current()) ?? activeWindow
                    var afterLabels = indexedLabels
                    var independentlyObserved = false
                    if let live = activeWindow, let ax = try? await Desktop.controls(in: live), !ax.isEmpty {
                        afterLabels = Array(ax.prefix(80))
                        independentlyObserved = true
                    }
                    // Match like-for-like native observations; OCR-inclusive snapshots
                    // are not evidence that a native click changed the UI.
                    if independentlyObserved, !Task.isCancelled, !UserTakeover.paused,
                       generation == UserTakeover.pauseGeneration,
                       let obs = observation, let identity = obs.identity(for: idx),
                       learned.insert(identity).inserted {
                        let sameWindow = activeWindow == win
                        let nativeBefore = (experienceBefore ?? []).filter { $0.actionRole != nil }
                        let nativeAfter = afterLabels.filter { $0.actionRole != nil }
                        if !nativeBefore.isEmpty, !nativeAfter.isEmpty {
                            let nativeChanged = !sameWindow || ActionLoopGuard.fingerprint(nativeBefore) != ActionLoopGuard.fingerprint(nativeAfter)
                            experience.record(obs, id: idx, outcome: nativeChanged ? .transition : .unchanged)
                            if nativeChanged { transitioned.append((obs, idx)) }
                        }
                    }
                    let after = ActionLoopGuard.fingerprint(afterLabels)
                    let changed = after != before
                    previousFingerprint = after
                    history.append("step \(step): clicked #\(idx) (\(targetLabel.text))\(changed ? "" : " [no visual change]")")
                    record?("click", activeWindow)
                    if loopGuard.record(actionKey: actionKey, changed: changed) {
                        return RunResult(succeeded: false,
                                         message: "Stopped repeating “\(targetLabel.text)” because the page did not move on. Say the next choice if you want me to continue.",
                                         activeWindow: activeWindow)
                    }
                } catch {
                    highlight(nil)
                    history.append("step \(step): click(\(targetLabel.text)) failed: \(error.localizedDescription)")
                }

            case "click_point":
                guard let x = action.x, let y = action.y, let win = activeWindow else {
                    history.append("step \(step): click_point unavailable")
                    continue
                }
                let actionKey = "point:\(x):\(y)"
                if loopGuard.shouldSkipRepeat(actionKey: actionKey, alreadySelected: false) {
                    history.append("step \(step): skipped repeated point \(x),\(y)")
                    if loopGuard.record(actionKey: actionKey, changed: false) {
                        return RunResult(succeeded: false,
                                         message: "Stopped repeating the same click. Say the next choice if you want me to continue.",
                                         activeWindow: activeWindow)
                    }
                    continue
                }
                if guideMode {
                    return RunResult(succeeded: true, message: "Guide mode: click point \(x), \(y).", activeWindow: activeWindow)
                }
                progress("Clicking…")
                do {
                    guard (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    if profile.family == .qwenVision {
                        guard let digest = visualDigest, let frame = try? await Desktop.captureFrame(in: win, maxDimension: 1600),
                              Desktop.bitmapDigest(frame) == digest else { throw WorkflowError.expired }
                        let local = CGPoint(x: win.bounds.width * CGFloat(x) / 1000, y: win.bounds.height * CGFloat(y) / 1000)
                        if indexedLabels.contains(where: { $0.rect.contains(local) && AppPreferencesStore.holdsForReview($0.text) }) {
                            return RunResult(succeeded: false, message: "Please confirm this sensitive action manually.", activeWindow: activeWindow)
                        }
                    }
                    try await Desktop.perform(.clickPoint(x: x, y: y, target: nil, kind: .single), in: win)
                    try? await Task.sleep(for: .milliseconds(450))
                    activeWindow = (try? Desktop.current()) ?? activeWindow
                    var changed = activeWindow?.id != win.id
                    if profile.family == .qwenVision, !changed,
                       let frame = try? await Desktop.captureFrame(in: win, maxDimension: 1600),
                       let afterDigest = Desktop.bitmapDigest(frame), let beforeDigest = visualDigest {
                        changed = afterDigest != beforeDigest
                    }
                    history.append("step \(step): clicked point \(x),\(y) \(changed ? "[observed change]" : "[change not verified]")")
                    _ = loopGuard.record(actionKey: actionKey, changed: changed)
                } catch {
                    history.append("step \(step): click_point failed: \(error.localizedDescription)")
                }

            case "type":
                guard let text = action.text, !text.isEmpty, let win = activeWindow else {
                    history.append("step \(step): type skipped (no text or window)")
                    continue
                }
                if guideMode {
                    return RunResult(succeeded: true, message: "Guide mode: type “\(text)”.", activeWindow: activeWindow)
                }
                progress("Typing…")
                do {
                    guard (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    let live = win
                    try await Desktop.perform(.type(text), in: live)
                    if action.submit {
                        try await Desktop.perform(.key(.return), in: live)
                    }
                    try? await Task.sleep(for: .milliseconds(350))
                    history.append("step \(step): typed text\(action.submit ? " + Enter" : "")")
                    record?("type", activeWindow)
                } catch {
                    history.append("step \(step): type failed: \(error.localizedDescription)")
                }

            case "shortcut":
                guard let keys = action.keys, !keys.isEmpty, let win = activeWindow else {
                    history.append("step \(step): shortcut skipped")
                    continue
                }
                if guideMode {
                    return RunResult(succeeded: true, message: "Guide mode: press \(keys).", activeWindow: activeWindow)
                }
                progress("Pressing \(keys)…")
                do {
                    guard (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    let live = win
                    try await Desktop.sendShortcutString(keys, in: live)
                    try? await Task.sleep(for: .milliseconds(300))
                    activeWindow = (try? Desktop.current()) ?? activeWindow
                    history.append("step \(step): shortcut(\(keys))")
                } catch {
                    history.append("step \(step): shortcut(\(keys)) failed: \(error.localizedDescription)")
                }

            case "scroll":
                guard let win = activeWindow else {
                    history.append("step \(step): scroll skipped (no window)")
                    continue
                }
                let up = action.direction == "up"
                let lines = max(1, min(20, action.amount ?? 5))
                if guideMode {
                    return RunResult(succeeded: true, message: "Guide mode: scroll \(up ? "up" : "down").", activeWindow: activeWindow)
                }
                progress("Scrolling \(up ? "up" : "down")…")
                do {
                    guard (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    let live = win
                    try await Desktop.perform(.scroll(up: up, lines: lines), in: live)
                    try? await Task.sleep(for: .milliseconds(300))
                    history.append("step \(step): scrolled \(up ? "up" : "down")")
                    record?(up ? "scroll-up" : "scroll-down", activeWindow)
                } catch {
                    history.append("step \(step): scroll failed: \(error.localizedDescription)")
                }

            case "undo":
                if guideMode {
                    return RunResult(succeeded: true, message: "Guide mode: undo the last step.", activeWindow: activeWindow)
                }
                progress("Undoing last step…")
                do {
                    if let win = activeWindow ?? (try? Desktop.current()) {
                        try await Desktop.perform(.shortcut(.commandZ), in: win)
                        history.append("step \(step): undid last step")
                    } else {
                        history.append("step \(step): undo skipped (no window)")
                    }
                } catch {
                    history.append("step \(step): undo failed: \(error.localizedDescription)")
                }

            case "wait":
                let ms = max(150, min(3000, action.ms ?? 600))
                progress("Waiting…")
                try? await Task.sleep(for: .milliseconds(ms))
                history.append("step \(step): waited \(ms)ms")

            default:
                history.append("step \(step): ignored unknown action \(action.action)")
            }
        }

        highlight(nil)
        return RunResult(succeeded: false, message: "Stopped after \(stepBudget) steps.", activeWindow: activeWindow)
    }

    // MARK: - General Compositional Offline Multi-Step Pipeline (No Hardcoded Phrases)

    enum LocalStep {
        case launchApp(name: String, url: String?)
        case openURL(url: String)
        case intent(raw: String)
    }

    /// Decomposes natural multi-clause commands (using general connectors like "and", "then", ",", "然后", "并", "去",
    /// or "open <url> in <browser>") against the live OS installed application list.
    /// Returns nil for single-window commands that should stay on the fast local path.
    static func parseCompositionalPlan(_ raw: String) -> [LocalStep]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Pattern A: "<open/visit/go to> <url> in <browser>" or "用 <browser> 打开 <url>"
        if let inBrowser = parseURLInBrowser(trimmed) {
            return [.launchApp(name: inBrowser.app, url: inBrowser.url)]
        }

        // Split on general English & Chinese clause connectors
        let clauses = splitClauses(trimmed)
        guard clauses.count >= 2 else { return nil }

        var steps = [LocalStep]()
        var hasDesktopLaunch = false
        for clause in clauses {
            if let url = extractURLClause(clause) {
                if case .launchApp(let prevApp, nil) = steps.last {
                    // Combine [launchApp(Browser), openURL(url)] into 1 atomic OS action!
                    steps[steps.count - 1] = .launchApp(name: prevApp, url: url)
                } else {
                    steps.append(.openURL(url: url))
                }
                hasDesktopLaunch = true
            } else if let app = extractAppLaunchClause(clause) {
                steps.append(.launchApp(name: app, url: nil))
                hasDesktopLaunch = true
            } else {
                steps.append(.intent(raw: clause))
            }
        }

        // Only hijack multi-clause input when at least one step opens an app or URL!
        return hasDesktopLaunch ? steps : nil
    }

    /// Pulls the query out of a follow-up search clause such as "search brooklyn"
    /// or "搜索布鲁克林". Returns nil when the clause is not a search.
    static func searchQuery(in clause: String) -> String? {
        let trimmed = clause.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"(?i)^(?:please[,\s]+)?(?:search(?:\s+for)?|look\s+up|find|查找|搜索|搜尋|搜一下|搜)\s*(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              match.numberOfRanges == 2,
              let range = Range(match.range(at: 1), in: trimmed)
        else { return nil }
        let query = String(trimmed[range])
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?。！？\"'“”"))
        return query.isEmpty ? nil : query
    }

    static func splitClauses(_ raw: String) -> [String] {
        let pattern = #"(?i)(?:\s*,?\s+(?:and\s+then|then|and)\s+|\s*[，,]\s*|\s*(?:然后|然後|接着|接著|再去|并且|並且|并|並)\s*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [raw] }
        let range = NSRange(raw.startIndex..., in: raw)
        var results = [String]()
        var cursor = raw.startIndex
        for match in regex.matches(in: raw, range: range) {
            guard let r = Range(match.range, in: raw) else { continue }
            let part = String(raw[cursor..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { results.append(part) }
            cursor = r.upperBound
        }
        let tail = String(raw[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { results.append(tail) }
        return results
    }

    private static func parseURLInBrowser(_ raw: String) -> (app: String, url: String)? {
        // e.g. "open chatgpt.com in safari", "visit github.com with chrome"
        let en = #"(?i)^(?:please[,\s]+)?(?:open|visit|go to|load)\s+(\S+)\s+(?:in|with|on|using)\s+(.+)$"#
        if let regex = try? NSRegularExpression(pattern: en),
           let m = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           m.numberOfRanges == 3,
           let r1 = Range(m.range(at: 1), in: raw),
           let r2 = Range(m.range(at: 2), in: raw),
           let url = normalizeURL(String(raw[r1])),
           let app = Desktop.resolveApplication(named: String(raw[r2])) {
            return (app.name, url)
        }
        // e.g. "用 Safari 打开 chatgpt.com"
        let zh = #"^(?:请|請)?(?:用|在)\s*(.+?)\s*(?:打开|打開|访问|訪問|浏览|瀏覽)\s*(\S+)$"#
        if let regex = try? NSRegularExpression(pattern: zh),
           let m = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           m.numberOfRanges == 3,
           let r1 = Range(m.range(at: 1), in: raw),
           let r2 = Range(m.range(at: 2), in: raw),
           let app = Desktop.resolveApplication(named: String(raw[r1])),
           let url = normalizeURL(String(raw[r2])) {
            return (app.name, url)
        }
        return nil
    }

    private static func extractURLClause(_ clause: String) -> String? {
        let stripped = stripLeadingActionVerb(clause)
        if let url = normalizeURL(stripped) { return url }
        if case .openAddress(let url) = Intent.parse(clause) { return url }
        return nil
    }

    private static func extractAppLaunchClause(_ clause: String) -> String? {
        let lower = clause.lowercased()
        let verbs = [
            "please ", "open ", "go to ", "switch to ", "launch ", "start ", "run ", "focus ", "bring up ",
            "打开", "打開", "启动", "啟動", "切换到", "切換到", "去", "开启", "開啟"
        ]
        var candidate = clause
        for verb in verbs {
            if lower.hasPrefix(verb) || candidate.hasPrefix(verb) {
                candidate = String(candidate.dropFirst(verb.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        guard !candidate.isEmpty else { return nil }
        return Desktop.resolveApplication(named: candidate)?.name
    }

    private static func stripLeadingActionVerb(_ clause: String) -> String {
        let pattern = #"(?i)^(?:please[,\s]+)?(?:(?:open|go to|visit|navigate to|load|browse to)\s+|(?:打开|打開|访问|訪問|去|进入|進入)\s*)"#
        return clause.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizeURL(_ raw: String) -> String? {
        if let site = WebsiteTarget.knownAddress(raw) { return site }
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "。！？，,!?\"'“”"))
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              value.rangeOfCharacter(from: .controlCharacters) == nil, !value.contains("@") else { return nil }
        if !value.lowercased().hasPrefix("http://") && !value.lowercased().hasPrefix("https://") {
            if value.hasSuffix("."), value.dropLast().contains(".") { value.removeLast() }
            guard let comp = URLComponents(string: "https://" + value),
                  let host = comp.host, host.contains("."),
                  host.range(of: #"^[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil,
                  let tld = host.split(separator: ".").last, tld.count >= 2,
                  tld.range(of: #"^[A-Za-z]+$"#, options: .regularExpression) != nil
            else { return nil }
            value = "https://" + value
        }
        guard let comp = URLComponents(string: value),
              ["http", "https"].contains(comp.scheme?.lowercased() ?? ""),
              comp.host?.isEmpty == false, comp.user == nil, comp.password == nil,
              let url = comp.url else { return nil }
        return url.absoluteString
    }

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
    }

    static func isGreetingOrIdentityQuery(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?。！？~～"))
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        let exactEN: Set<String> = [
            "hi", "hello", "hey", "yo", "hiya", "sup", "greetings",
            "good morning", "good afternoon", "good evening", "good night",
            "how are you", "how's it going", "what's up", "whats up",
            "thanks", "thank you", "thx", "ok", "okay", "bye", "goodbye",
            "who are you", "what are you", "what can you do", "help", "test", "testing"
        ]
        if exactEN.contains(lower) { return true }
        if lower.range(of: #"^(?:hi|hello|hey)(?:[\s,!]+(?:blinkdive|there|assistant|ai))?$"#, options: .regularExpression) != nil {
            return true
        }
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
        let exactZH: Set<String> = [
            "你好", "您好", "哈囉", "哈啰", "嗨", "早安", "早上好", "午安", "下午好",
            "晚安", "晚上好", "在嗎", "在吗", "謝謝", "谢谢", "感謝", "感谢",
            "你是誰", "你是谁", "你是什麼", "你是什么", "你能做什麼", "你能做什么",
            "你能幹嘛", "你能干嘛", "你會什麼", "你会什么", "幫助", "帮助", "測試", "测试"
        ]
        return exactZH.contains(compact)
    }

    static func isNaturalQuestionOrSentence(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasSuffix("?") || trimmed.hasSuffix("？") { return true }
        if trimmed.range(of: #"(?i)^(?:what|why|how|when|where|who|which|can you|could you|would you|will you|do you|are you|is there|tell me|explain|describe|summarize|translate|write|draft|help me|i want|i need)\b"#, options: .regularExpression) != nil {
            return true
        }
        if trimmed.range(of: #"^(?:什麼|什么|為什麼|为什么|怎麼|怎么|怎樣|怎样|哪裡|哪里|誰|谁|幫我|帮我|請幫|请帮|告訴我|告诉我|解釋|解释|翻譯|翻译|總結|总结|寫一|写一|請問|请问|可以幫|可以帮|能不能)"#, options: .regularExpression) != nil {
            return true
        }
        if trimmed.split(whereSeparator: \.isWhitespace).count >= 4 { return true }
        if containsCJK(trimmed) && trimmed.count >= 6 { return true }
        return false
    }

    static func offlineAssistantReply(for raw: String) -> String {
        let zh = containsCJK(raw)
        if isGreetingOrIdentityQuery(raw) {
            return zh
                ? "你好！我是 BlinkDive 桌面 AI 助手。目前離線已支援打開任意 App／網站、滾動與操作；點擊右側「Connect AI model」登入 ChatGPT 或連接任意 AI 模型後，即可自然對話並全自動幫你操控整台 Mac。"
                : "Hi! I’m BlinkDive, your desktop AI assistant. Offline I can launch any app or website, scroll, click, and type. Click “Connect AI model” to sign in with ChatGPT or connect any model for natural conversation and full autonomous control."
        }
        return zh
            ? "目前尚未連接 AI 模型。點擊右側「Connect AI model」登入 ChatGPT 或連接任意提供商，即可自然對話並全自動操作整台 Mac。"
            : "No AI model is connected yet. Click “Connect AI model” to sign in with ChatGPT or connect any provider for natural conversation and autonomous computer control."
    }
}
