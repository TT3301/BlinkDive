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
        var continuity = ApplicationContinuity(activeWindow?.pid)
        let installedApps = Array(Desktop.installedAppNames().prefix(120))
        var loopGuard = ActionLoopGuard()
        let experience = DesktopExperience.shared
        let finalEvidence = DesktopExperience.finalEvidence(goal)
        var initialEvidence: Bool? = nil
        var evidenceWindow: DiveCore.Window? = nil
        var learned = Set<String>()
        var transitioned = [(DesktopExperience.Observation, Int)]()
        var dispatched = 0
        var completion = CompletionProgress()
        var verifiedEditWindow: DiveCore.Window?
        var missingVisualObservations = 0
        var invalidDecisionRetries = 0
        var pendingRow:(entity:String,window:DiveCore.Window)?
        var rowEverConfirmed=false
        var rowScopeLost=false
        let requiredCommitVerb=CommitPrerequisites.requiredFinalCommit(goal)
        var confirmedCommit=false
        var commitFence=CommitDispatchFence()
        var protectedToggles=ProtectedToggleInvariant()
        let protectedNames=NegativeAuthorization.protectedUnchangedNames(goal)
        func protectedScope(_ window:DiveCore.Window)->String {
            let title=Desktop.listExternalWindows().first(where:{$0.windowId==window.id && $0.pid==window.pid})?.title ?? ""
            return "\(window.pid):\(window.id):\(title.hashValue)"
        }
        func protectedChanges(_ window:DiveCore.Window,_ labels:[DiveCore.Label])->[String] {
            guard !protectedNames.isEmpty else{return []}
            let controls=labels.enumerated().map {i,label in Planner.DesktopControlSummary(id:i+1,text:label.text,role:label.semanticRole ?? label.actionRole,selected:label.isChecked,actionable:label.actionRole != nil)}
            return protectedToggles.observe(scope:protectedScope(window),controls:controls,names:protectedNames)
        }
        // A strict literal sequence is a separate local route, not a
        // heuristic for arbitrary semantic tasks. Each operation is tracked
        // by an independent verified transition, not model "done".
        var literalSequence = !guideMode && !TargetEvidence.requiresPrivateInput(goal) ? LiteralSequence.parse(goal) : nil

        // This is evidence of a state transition, not proof of the whole task.
        func observedTransition(from window: DiveCore.Window, labels before: [DiveCore.Label],
                                digest: Data?) async -> Bool {
            guard let live = try? Desktop.current(), live.pid == window.pid else { return false }
            if live.id != window.id { return true }
            if profile.usesGroundedWindowImage, let digest,
               let frame = try? await Desktop.captureFrame(in: live, maxDimension: 1600),
               let after = Desktop.bitmapDigest(frame) {
                return digest != after
            }
            if !profile.usesGroundedWindowImage, !before.isEmpty,
               let after = try? await Desktop.controls(in: live), !after.isEmpty {
                return ActionLoopGuard.fingerprint(Array(after.prefix(80))) != ActionLoopGuard.fingerprint(before)
            }
            return false
        }

        var step = 1
        while step <= stepBudget {
            if Task.isCancelled {
                return RunResult(succeeded: false, message: "Stopped.", activeWindow: activeWindow)
            }
            guard let handoff = await waitForTakeover(progress: progress) else {
                return RunResult(succeeded: false, message: "Stopped.", activeWindow: activeWindow)
            }
            if !handoff.summary.isEmpty {
                if literalSequence != nil || rowEverConfirmed {
                    return RunResult(succeeded:false,message:"The scoped operation was interrupted by manual input. No remaining operation was dispatched.",activeWindow:activeWindow)
                }
                pendingRow=nil
                confirmedCommit=false
                history.append(handoff.summary)
                transitioned.removeAll()
                evidenceWindow = nil
                initialEvidence = nil
                dispatched = 0
                completion.reset()
                verifiedEditWindow = nil
            }
            if commitFence.state == .attempted && !confirmedCommit {
                return RunResult(succeeded:false,message:"The final commit was attempted once, but completion could not be independently verified. It was not retried.",activeWindow:activeWindow)
            }
            if literalSequence?.isComplete == true {
                if requiredCommitVerb != nil && !confirmedCommit {
                    return RunResult(succeeded:false,message:"The local operations were dispatched, but the final commit could not be independently confirmed.",activeWindow:activeWindow)
                }
                return RunResult(succeeded:true,message:"Verified all requested local operations.",activeWindow:activeWindow)
            }
            let activeGoal = literalSequence?.current?.clause ?? goal
            let generation = UserTakeover.pauseGeneration
            progress("Step \(step) · Observing…")

            // Refresh live desktop state (window changes are normal and tracked automatically)
            let openWindows = Desktop.listExternalWindows()
            if let live = try? Desktop.current() {
                // Only explicit open/focus actions or a user takeover may
                // intentionally move the workflow into another application.
                if !continuity.accept(live.pid, userTakeover: !handoff.summary.isEmpty) {
                    highlight(nil)
                    Timings.event("planner_unexpected_application_switch")
                    return RunResult(succeeded: false,
                                     message: "The frontmost application changed unexpectedly. No further actions were executed.",
                                     activeWindow: live)
                }
                activeWindow = live
            } else {
                // Without a live foreground window, the planner may explicitly
                // focus an application, but must not act on a background window.
                activeWindow = nil
            }

            if Desktop.hasProtectedConsentOverlay(over: activeWindow) {
                highlight(nil)
                return RunResult(succeeded: false, message: "macOS is waiting for a system permission or security confirmation. Please complete it before continuing.", activeWindow: activeWindow)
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
                if (indexedLabels.count < 8 || profile.usesGroundedWindowImage), CGPreflightScreenCaptureAccess(),
                   let merged = try? await Desktop.labels(in: win, mode: .fast) {
                    indexedLabels = AgentObservation.prioritized(merged, goal: activeGoal)
                }
                if profile.usesGroundedWindowImage, (planner.api == .chat || planner.api == .ollama),
                   CGPreflightScreenCaptureAccess(), (try? Desktop.current()) == win,
                   let frame = try? await Desktop.captureFrame(in: win, maxDimension: 1600) {
                    visualJPEG = Desktop.videoJPEG(frame, maxDimension: 1600, quality: 0.85)
                    visualDigest = Desktop.bitmapDigest(frame)
                }
                if (try? Desktop.current()) != win { step += 1; continue }
            }

            // Capture itself may cause a system consent sheet to appear. Never
            // submit an observation or an action while the sheet is present.
            if Desktop.hasProtectedConsentOverlay(over: activeWindow) {
                highlight(nil)
                return RunResult(succeeded: false, message: "macOS is waiting for a system permission or security confirmation. Please complete it before continuing.", activeWindow: activeWindow)
            }
            if profile.usesGroundedWindowImage, activeWindow != nil, visualJPEG == nil {
                missingVisualObservations += 1
                Timings.event("planner_missing_visual_observation")
                if missingVisualObservations >= 3 {
                    return RunResult(succeeded: false, message: "Could not obtain a fresh screenshot of the target window.", activeWindow: activeWindow)
                }
                try? await Task.sleep(for: .milliseconds(250))
                continue
            }
            missingVisualObservations = 0
            let appID = activeWindow.flatMap { Desktop.applicationIdentifier(for: $0) } ?? "none"
            Timings.event("planner_observation_\(appID.replacingOccurrences(of: ",", with: "_"))_controls_\(indexedLabels.count)_image_\(visualJPEG == nil ? 0 : 1)")

            // A pause invalidates both a partial observation and any action planned from it.
            guard !UserTakeover.paused, generation == UserTakeover.pauseGeneration, !Task.isCancelled else { continue }
            let observation = literalSequence == nil && !guideMode && activeWindow != nil ? experience.observe(goal: goal,
                app: activeWindow.flatMap { Desktop.applicationIdentifier(for: $0) } ?? "",
                scene: activeWindow.flatMap { win in openWindows.first { $0.windowId == win.id }?.title } ?? "",
                candidates: indexedLabels.enumerated().map { index, label in
                    .init(id: index + 1, text: label.text, role: label.actionRole ?? "", checked: label.isChecked)
                }) : nil
            if literalSequence == nil, !guideMode, (requiredCommitVerb==nil || confirmedCommit), let finalEvidence, let win = activeWindow, !indexedLabels.isEmpty {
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
            if let live=activeWindow,!protectedChanges(live,indexedLabels).isEmpty {
                return RunResult(succeeded:false,message:"A control explicitly marked unchanged no longer matches its observed starting state. Further operations stopped.",activeWindow:activeWindow)
            }
            let priorities = experience.priorities(observation)
            let scopeWindows = openWindows.prefix(20).map {
                Planner.DesktopWindowSummary(app:$0.app,title:$0.title,isFrontmost:$0.isFrontmost && $0.windowId==activeWindow?.id,
                                             windowId:$0.windowId,display:$0.display)
            }
            var verifiedRow:String?
            if let pending=pendingRow, let live=activeWindow, live.id==pending.window.id,live.pid==pending.window.pid {
                let title=scopeWindows.first(where:{$0.windowId==live.id})?.title ?? ""
                let headings=indexedLabels.filter{$0.semanticRole=="AXStaticText" || $0.semanticRole=="AXHeading"}.map(\.text)
                if RowReference.confirms(entity:pending.entity,windowTitle:title,headingTexts:headings) {
                    verifiedRow=pending.entity;rowEverConfirmed=true
                } else {pendingRow=nil}
            } else {pendingRow=nil}
            if rowEverConfirmed && verifiedRow==nil {rowScopeLost=true}
            let fieldAssignments=FieldAuthorization.assignments(activeGoal,windows:scopeWindows,verifiedRow:verifiedRow)
            let context = Planner.DesktopAgentContext(
                goal: activeGoal,
                previousExchange: previousExchange,
                frontmostApp: frontmostApp,
                openWindows: scopeWindows,
                installedApps: installedApps,
                controls: indexedLabels.enumerated().sorted {
                    let left = priorities[$0.offset + 1, default: 0]
                    let right = priorities[$1.offset + 1, default: 0]
                    return left == right ? $0.offset < $1.offset : left > right
                }.map { idx, label in
                    let b = activeWindow?.bounds
                    var assignmentSatisfied:Bool?
                    if let win=activeWindow,(label.isEditableTarget || label.actionRole=="AXPopUpButton"),label.actionRole != nil {
                        let candidates=fieldAssignments.filter{normalize($0.label)==normalize(label.text)}
                        let matching = indexedLabels.filter{($0.isEditableTarget || $0.actionRole=="AXPopUpButton") && $0.actionRole != nil && normalize($0.text)==normalize(label.text)}
                        if candidates.count==1,matching.count==1 {
                            assignmentSatisfied=label.actionRole=="AXPopUpButton" ? Desktop.reviewedPopupMatches(label,text:candidates[0].value,in:win) : Desktop.reviewedFieldMatches(label,text:candidates[0].value,in:win)
                        }
                    }
                    return Planner.DesktopControlSummary(id: idx + 1, text: label.text, role: label.semanticRole ?? label.actionRole,
                                                  selected: label.isChecked, focused: label.isFocused,
                                                  x: b.map { max(0, min(1000, Int(label.rect.midX * 1000 / max(1, $0.width)))) },
                                                  y: b.map { max(0, min(1000, Int(label.rect.midY * 1000 / max(1, $0.height)))) },
                                                  nearby: AgentObservation.nearbyEvidence(for: label, in: indexedLabels),
                                                  actionable: label.semanticRole != nil ? label.actionRole != nil : nil,
                                                  assignmentSatisfied: assignmentSatisfied)
                },
                history: literalSequence == nil ? Array(history.suffix(16)) + [experience.hint(observation)].compactMap { $0 } : [],
                verifiedRow:verifiedRow,finalCommitConfirmed:confirmedCommit
            )

            progress(step == 1 ? "Thinking with \(planner.model)…" : "Step \(step) · Planning with \(planner.model)…")
            let screenshot = visualJPEG
            let localChoice = literalSequence == nil ? ExplicitActionGuard.Choice.none : ExplicitActionGuard.directChoice(context:context)
            if literalSequence != nil {
                if case .already(let name) = localChoice {
                    guard let kind=literalSequence?.current?.kind,let win=activeWindow,
                          let live=try? await Desktop.controls(in:win),
                          !Task.isCancelled,!UserTakeover.paused,generation==UserTakeover.pauseGeneration,
                          (try? Desktop.current())==win else {
                        return RunResult(succeeded:false,message:"The already satisfied operation could not be reverified.",activeWindow:activeWindow)
                    }
                    var verified=false
                    if case .checkbox(let wanted)=kind {
                        let matches=live.filter{$0.actionRole=="AXCheckBox" && normalize($0.text)==normalize(name)}
                        verified=matches.count==1 && matches.first?.isChecked==wanted
                    } else if case .fill=kind {
                        let matches=live.filter{($0.isEditableTarget || $0.actionRole=="AXPopUpButton") && $0.actionRole != nil && normalize($0.text)==normalize(name)}
                        let values=fieldAssignments.filter{normalize($0.label)==normalize(name)}
                        if matches.count==1,values.count==1 {
                            verified=(matches[0].actionRole=="AXPopUpButton" ? Desktop.reviewedPopupMatches(matches[0],text:values[0].value,in:win) : Desktop.reviewedFieldMatches(matches[0],text:values[0].value,in:win))==true
                        }
                    }
                    guard verified else {
                        return RunResult(succeeded:false,message:"The verified state changed before the next local operation.",activeWindow:activeWindow)
                    }
                    _ = literalSequence?.advance(verified:true)
                    step += 1
                    continue
                }
                let matchingKind:Bool
                switch (literalSequence?.current?.kind,localChoice) {
                case (.some(.fill),.fill), (.some(.fill),.selectOption), (.some(.checkbox(_)),.click), (.some(.click),.click), (_,.ambiguous): matchingKind=true
                default: matchingKind=false
                }
                if !matchingKind {
                    // Before the first operation, an unknown control can still
                    // be handled by the regular model route. After partial
                    // execution don't restart the entire request blindly.
                    if literalSequence?.completed == 0 { literalSequence = nil; continue }
                    return RunResult(succeeded:false,message:"A remaining local operation could not be uniquely verified on this screen.",activeWindow:activeWindow)
                }
            }
            let useLiteral=literalSequence != nil
            let planning = Task {
                if useLiteral {
                    return Planner.localLiteralAction(context)
                }
                return try await planner.nextDesktopAction(context, screenJPEG: screenshot) { Timings.recordUsage($0) }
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
            case .success(let value):
                if let reason=value.reason, ["Explicit field assignment conflict","Invalid or disabled live control ID","Explicit window scope conflict","Unverified commit prerequisites","Explicit negative instruction conflict"].contains(reason) {
                    if invalidDecisionRetries==0 {
                        invalidDecisionRetries += 1
                        history.append("A proposed action was blocked by independent verification: \(reason). No action was dispatched. Reobserve and choose another remaining authorized step.")
                        Timings.event("planner_rejected_reobserve")
                        continue
                    }
                    return RunResult(succeeded:false,message:"The model could not propose a verified authorized operation. No rejected action was executed.",activeWindow:activeWindow)
                }
                action = value
                invalidDecisionRetries = 0
                Timings.event("planner_action_\(value.action)")
            case .failure(let error):
                // Invalid JSON is not a user error. Reobserve once, never
                // dispatch an unvalidated proposal or reuse stale coordinates.
                if let workflow = error as? WorkflowError, workflow == .invalid {
                    if invalidDecisionRetries == 0 {
                        invalidDecisionRetries += 1
                        history.append("Planner produced an invalid action. No action was dispatched. Reobserve and return exactly one valid action.")
                        Timings.event("planner_invalid_reobserve")
                        continue
                    }
                    return RunResult(succeeded:false,message:"The model returned an invalid action twice. No unverified operation was executed.",activeWindow:activeWindow)
                }
                return RunResult(succeeded: false, message: error.localizedDescription, activeWindow: activeWindow)
            }
            if rowScopeLost && !["reply","ask","done","wait"].contains(action.action) {
                return RunResult(succeeded:false,message:"The previously verified editor is no longer visible. No further operation was dispatched.",activeWindow:activeWindow)
            }
            // The system prompt may appear while the model is thinking.
            // Refuse every mutating action if the desktop is now blocked.
            if !["reply", "ask", "done"].contains(action.action),
               Desktop.hasProtectedConsentOverlay(over: activeWindow) {
                highlight(nil)
                return RunResult(succeeded: false, message: "macOS is waiting for a system permission or security confirmation. Please complete it before continuing.", activeWindow: activeWindow)
            }
            defer { step += 1 }
            // Native Undo is not a generic inverse for clicks or app switches.
            // Keep one verified text edit as the only local Undo candidate.
            if !["undo", "wait", "scroll", "reply", "ask", "done"].contains(action.action) {
                verifiedEditWindow = nil
            }
            if !["reply", "ask", "done", "wait"].contains(action.action) {
                confirmedCommit=false
                completion.beganAction()
            }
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
                if !guideMode && ((rowScopeLost && !confirmedCommit) || (requiredCommitVerb != nil && !confirmedCommit) ||
                                  !completion.mayAcceptPlannerDone(requiresIndependentFinalState: finalEvidence != nil) ||
                                  (WindowScopeAuthorization.hasRemainingOperation(goal) && dispatched==0)) {
                    Timings.event("planner_completion_unverified")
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
                        let opened = try? Desktop.current()
                        activeWindow = opened ?? activeWindow
                        continuity.authorizeTransition(to: opened?.pid)
                        history.append("step \(step): \(msg)")
                        continue
                    }
                    if let url = action.url, !url.isEmpty {
                        let msg = try await Desktop.launchApplication(named: appName, url: normalizeURL(url) ?? url)
                        try? await Task.sleep(for: .milliseconds(550))
                        let opened = try? Desktop.current()
                        activeWindow = opened ?? activeWindow
                        continuity.authorizeTransition(to: opened?.pid)
                        history.append("step \(step): \(msg)")
                        dispatched += 1
                        record?("open", activeWindow)
                    } else {
                        let (msg, win) = try await Desktop.launchAndWaitForWindow(named: appName)
                        activeWindow = win ?? activeWindow
                        continuity.authorizeTransition(to: win?.pid)
                        if win != nil { completion.verified() }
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
                    let opened = try? Desktop.current()
                    activeWindow = opened ?? activeWindow
                    continuity.authorizeTransition(to: opened?.pid)
                    history.append("step \(step): \(msg)")
                } catch {
                    history.append("step \(step): open_url failed: \(error.localizedDescription)")
                }

            case "focus_window":
                let query = (action.app ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let focusKey = "focus:\(query)"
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
                guard matches.count == 1, let win = matches.first else {
                    history.append(matches.isEmpty ? "step \(step): no matching visible window; use launch_app only if the user requested opening an app" : "step \(step): multiple windows match; select an exact window ID")
                    if loopGuard.record(actionKey: focusKey, changed: false) {
                        return RunResult(succeeded: false, message: "No unique matching window was found.", activeWindow: activeWindow)
                    }
                    continue
                }
                if win.isFrontmost || (activeWindow?.id == win.windowId && activeWindow?.pid == win.pid) {
                    history.append("step \(step): requested window is already active; use the current screen controls to complete the next subgoal, do not focus it again")
                    if loopGuard.record(actionKey: focusKey, changed: false) {
                        return RunResult(succeeded: false, message: "The requested window is already focused; the task did not advance.", activeWindow: activeWindow)
                    }
                    continue
                }
                if guideMode {
                    return RunResult(succeeded: true, message: "Guide mode: next step is switch to \(win.app).", activeWindow: activeWindow)
                }
                progress("Switching to \(win.app)…")
                guard !Task.isCancelled, generation == UserTakeover.pauseGeneration, !UserTakeover.paused,
                      !Desktop.hasProtectedConsentOverlay(over: nil) else {
                    return RunResult(succeeded: false, message: "Window switch paused or blocked by a system confirmation.", activeWindow: activeWindow)
                }
                if let focused = try? await Desktop.activateWindow(windowId: win.windowId) {
                    activeWindow = focused.window
                    continuity.authorizeTransition(to: focused.window.pid)
                    history.append("step \(step): verified focus of \(win.app)")
                    completion.verified()
                    _ = loopGuard.record(actionKey: focusKey, changed: true)
                } else {
                    history.append("step \(step): could not confirm window focus")
                    if loopGuard.record(actionKey: focusKey, changed: false) {
                        return RunResult(succeeded: false, message: "Could not verify the requested window switch.", activeWindow: activeWindow)
                    }
                }

            case "click":
                guard let idx = action.id, idx >= 1, idx <= indexedLabels.count, let win = activeWindow else {
                    history.append(indexedLabels.isEmpty
                        ? "step \(step): no indexed controls exist; use a visually grounded click_point or ask, never invent an ID"
                        : "step \(step): click ID \(action.id ?? 0) is not present in the current observation; choose an actual current control ID")
                    continue
                }
                let targetLabel = indexedLabels[idx - 1]
                if targetLabel.semanticRole != nil && targetLabel.actionRole == nil {
                    return RunResult(succeeded:false,message:"The selected native control is disabled or read-only. No click was dispatched.",activeWindow:activeWindow)
                }
                Timings.event("planner_click_role_\(targetLabel.actionRole ?? targetLabel.semanticRole ?? "ocr")")
                let actionKey = "click:\(AgentObservation.actionKey(targetLabel, windowID: win.id))"
                let wantsClear = activeGoal.range(of: #"(?i)uncheck|turn off|disable|关闭|關閉|取消勾选|取消勾選|关掉|關掉"#, options: .regularExpression) != nil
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
                    if profile.usesGroundedWindowImage {
                        let refreshed = try await Desktop.labels(in: win, mode: .fast)
                        guard let candidate = AgentObservation.revalidate(targetLabel, candidates: refreshed)
                        else { throw WorkflowError.expired }
                        fresh = candidate
                    }
                    let before = ActionLoopGuard.fingerprint(indexedLabels)
                    let experienceBefore = observation?.identity(for: idx) != nil
                        ? (try? await Desktop.controls(in: win)) : nil
                    guard !Task.isCancelled, generation == UserTakeover.pauseGeneration,
                          !UserTakeover.paused, (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    let finalCommitClick=requiredCommitVerb.map{CommitPrerequisites.matchesCommitControl(targetLabel.text,verb:$0)} ?? false
                    if finalCommitClick && !commitFence.begin() {
                        return RunResult(succeeded:false,message:"A final commit was already attempted. It was not repeated.",activeWindow:activeWindow)
                    }
                    try await Desktop.perform(.click(fresh), in: win)
                    dispatched += 1
                    try? await Task.sleep(for: .milliseconds(450))
                    highlight(nil)
                    if let live = try? Desktop.current(), live.pid != win.pid {
                        highlight(nil)
                        Timings.event("planner_unexpected_application_switch")
                        return RunResult(succeeded: false,
                                         message: "The action changed to another application unexpectedly. No further actions were executed.",
                                         activeWindow: live)
                    }
                    activeWindow = (try? Desktop.current()) ?? activeWindow
                    var afterLabels = indexedLabels
                    var independentlyObserved = false
                    if let live = activeWindow, let ax = try? await Desktop.controls(in: live), !ax.isEmpty {
                        afterLabels = Array(ax.prefix(80))
                        independentlyObserved = true
                    }
                    if independentlyObserved,let live=activeWindow,!protectedChanges(live,afterLabels).isEmpty {
                        return RunResult(succeeded:false,message:"A protected checkbox changed during the operation. Further actions were stopped.",activeWindow:activeWindow)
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
                    // Compare observations from the same modality, not OCR to AX.
                    // A new window is an observed transition; otherwise a refresh
                    // failure is unverified, never evidence of success.
                    var changed = activeWindow?.id != win.id
                    if let live = activeWindow, !changed {
                        if profile.usesGroundedWindowImage,
                           let fresh = try? await Desktop.labels(in: live, mode: .fast) {
                            changed = ActionLoopGuard.fingerprint(AgentObservation.prioritized(fresh, goal: activeGoal)) != before
                        } else if !profile.usesGroundedWindowImage, independentlyObserved {
                            changed = ActionLoopGuard.fingerprint(afterLabels) != before
                        }
                    }
                    if !finalCommitClick,let sequenceStep = literalSequence?.current {
                        var verified = changed
                        if case .checkbox(let wanted) = sequenceStep.kind {
                            let same=afterLabels.filter { candidate in
                                candidate.actionRole=="AXCheckBox" && normalize(candidate.text)==normalize(targetLabel.text) &&
                                abs(candidate.rect.midX-targetLabel.rect.midX)<=6 && abs(candidate.rect.midY-targetLabel.rect.midY)<=6
                            }
                            verified = independentlyObserved && activeWindow == win && same.count==1 && same.first?.isChecked==wanted
                        }
                        guard verified, !Task.isCancelled, !UserTakeover.paused,
                              generation==UserTakeover.pauseGeneration else {
                            return RunResult(succeeded:false,message:"The local operation did not have a verified result; remaining steps were not dispatched.",activeWindow:activeWindow)
                        }
                        _ = literalSequence?.advance(verified:true)
                    }
                    if finalCommitClick,let verb=requiredCommitVerb {
                        let beforeStatus=indexedLabels.filter{$0.semanticRole=="AXStaticText" || $0.semanticRole=="AXHeading"}.map(\.text)
                        let gate=CommitPrerequisites.check(action:"click",id:idx,keys:nil,submit:false,context:context)
                        var proof=false
                        if gate == .verified || gate == .notApplicable {
                            // One bounded, read-only reobservation accommodates
                            // delayed UI confirmation without repeating Save.
                            for attempt in 0..<2 {
                                if attempt>0 {try? await Task.sleep(for:.milliseconds(450))}
                                guard let live=activeWindow,!Task.isCancelled,!UserTakeover.paused,
                                      generation==UserTakeover.pauseGeneration,(try? Desktop.current())==live,
                                      let fresh=try? await Desktop.labels(in:live,mode:.fast),
                                      !Task.isCancelled,!UserTakeover.paused,generation==UserTakeover.pauseGeneration else{break}
                                if !protectedChanges(live,fresh).isEmpty {
                                    return RunResult(succeeded:false,message:"A protected checkbox changed before the final confirmation. Further operations stopped.",activeWindow:activeWindow)
                                }
                                let afterStatus=fresh.filter{$0.semanticRole=="AXStaticText" || $0.semanticRole=="AXHeading"}.map(\.text)
                                if CommitPrerequisites.confirms(verb:verb,before:beforeStatus,after:afterStatus) {proof=true;break}
                            }
                        }
                        confirmedCommit=commitFence.confirm(observed:proof)
                        if confirmedCommit {
                            completion.verified()
                            if literalSequence?.current != nil {_ = literalSequence?.advance(verified:true)}
                            Timings.event("planner_commit_independently_verified")
                            highlight(nil)
                            // A save banner proves the commit, not any
                            // unsupported earlier goal. Require the whole
                            // explicit plan or independent terminal evidence.
                            if CommitPrerequisites.recovery(context:context) == .verified || literalSequence?.isComplete==true {
                                return RunResult(succeeded:true,message:"Verified all explicit prerequisites and the final commit.",activeWindow:activeWindow)
                            }
                            return RunResult(succeeded:false,message:"The final commit was confirmed, but the entire requested outcome was not independently verified.",activeWindow:activeWindow)
                        }
                        highlight(nil)
                        return RunResult(succeeded:false,message:"The final commit was attempted once, but no new confirmation could be verified. It was not retried.",activeWindow:activeWindow)
                    }
                    if changed {
                        completion.verified()
                        // Only a click selected by independent exact row
                        // disambiguation may establish a pending row binding.
                        if case .click(let expected)=ExplicitActionGuard.directChoice(context:context),expected==idx,
                           let entity=RowReference.proposedEntity(goal:goal,id:idx,controls:context.controls),
                           let live=activeWindow,!Task.isCancelled,!UserTakeover.paused,
                           generation==UserTakeover.pauseGeneration {
                            pendingRow=(entity,live)
                        }
                    }
                    history.append("step \(step): clicked #\(idx) (\(targetLabel.text))\(changed ? "" : " [no visual change]")")
                    record?("click", activeWindow)
                    if loopGuard.record(actionKey: actionKey, changed: changed) {
                        return RunResult(succeeded: false,
                                         message: "Stopped repeating “\(targetLabel.text)” because the page did not move on. Say the next choice if you want me to continue.",
                                         activeWindow: activeWindow)
                    }
                } catch {
                    highlight(nil)
                    Timings.event("planner_click_failed")
                    if let live = try? Desktop.current(), live.pid != win.pid {
                        highlight(nil)
                        Timings.event("planner_unexpected_application_switch")
                        return RunResult(succeeded: false,
                                         message: "The target application unexpectedly lost focus. No further actions were executed.",
                                         activeWindow: live)
                    }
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
                    if profile.usesGroundedWindowImage {
                        guard let digest = visualDigest, let frame = try? await Desktop.captureFrame(in: win, maxDimension: 1600),
                              Desktop.bitmapDigest(frame) == digest else { throw WorkflowError.expired }
                        let local = CGPoint(x: win.bounds.width * CGFloat(x) / 1000, y: win.bounds.height * CGFloat(y) / 1000)
                        if indexedLabels.contains(where: { $0.rect.contains(local) && AppPreferencesStore.holdsForReview($0.text) }) {
                            return RunResult(succeeded: false, message: "Please confirm this sensitive action manually.", activeWindow: activeWindow)
                        }
                        // A point proposal cannot bypass native evidence that
                        // the hit element is disabled. Static child labels may
                        // overlap a legitimate enabled control, so only stop
                        // when no actionable native hit exists.
                        for (offset,label) in indexedLabels.enumerated() where label.rect.contains(local) {
                            if let c=context.controls.first(where:{$0.id==offset+1}),CommitPrerequisites.wouldRepeatOrGuessToggle(c,context:context) {
                                return RunResult(succeeded:false,message:"The visual point would toggle an already satisfied or unknown checkbox. No click was dispatched.",activeWindow:activeWindow)
                            }
                            if let verb=requiredCommitVerb,CommitPrerequisites.matchesCommitControl(label.text,verb:verb) {
                                return RunResult(succeeded:false,message:"The final commit requires the exact native control, not an unverified point.",activeWindow:activeWindow)
                            }
                            let pending=CommitPrerequisites.check(action:"click",id:offset+1,keys:nil,submit:false,context:context)
                            if pending != .notApplicable && pending != .verified {
                                return RunResult(succeeded:false,message:"The visual point would commit before the requested prerequisites were verified. No click was dispatched.",activeWindow:activeWindow)
                            }
                        }
                        let nativeHits=indexedLabels.filter{$0.semanticRole != nil && $0.rect.contains(local)}
                        if !nativeHits.contains(where:{$0.actionRole != nil}),
                           nativeHits.contains(where:{$0.semanticRole != "AXStaticText" && $0.actionRole == nil}) {
                            return RunResult(succeeded:false,message:"The visual point overlaps a disabled native control. No click was dispatched.",activeWindow:activeWindow)
                        }
                    }
                    guard !Task.isCancelled, generation == UserTakeover.pauseGeneration,
                          !UserTakeover.paused, (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    try await Desktop.perform(.clickPoint(x: x, y: y, target: nil, kind: .single), in: win)
                    try? await Task.sleep(for: .milliseconds(450))
                    if let live = try? Desktop.current(), live.pid != win.pid {
                        highlight(nil)
                        Timings.event("planner_unexpected_application_switch")
                        return RunResult(succeeded: false,
                                         message: "The action changed to another application unexpectedly. No further actions were executed.",
                                         activeWindow: live)
                    }
                    activeWindow = (try? Desktop.current()) ?? activeWindow
                    var changed = activeWindow?.id != win.id
                    if profile.usesGroundedWindowImage, !changed,
                       let frame = try? await Desktop.captureFrame(in: win, maxDimension: 1600),
                       let afterDigest = Desktop.bitmapDigest(frame), let beforeDigest = visualDigest {
                        changed = afterDigest != beforeDigest
                    }
                    if changed { completion.verified() }
                    history.append("step \(step): clicked point \(x),\(y) \(changed ? "[observed change]" : "[change not verified]")")
                    _ = loopGuard.record(actionKey: actionKey, changed: changed)
                } catch {
                    if let live = try? Desktop.current(), live.pid != win.pid {
                        highlight(nil)
                        Timings.event("planner_unexpected_application_switch")
                        return RunResult(succeeded: false,
                                         message: "The target application unexpectedly lost focus. No further actions were executed.",
                                         activeWindow: live)
                    }
                    history.append("step \(step): click_point failed: \(error.localizedDescription)")
                }

            case "select_option":
                guard let idx=action.id,idx>=1,idx<=indexedLabels.count,let value=action.text,!value.isEmpty,let win=activeWindow else {
                    return RunResult(succeeded:false,message:"No verified native popup selection was available.",activeWindow:activeWindow)
                }
                let label=indexedLabels[idx-1]
                guard label.actionRole=="AXPopUpButton",FieldAuthorization.permits(target:label.text,value:value,goal:activeGoal,windows:scopeWindows,verifiedRow:verifiedRow),
                      !NegativeAuthorization.denies(action:"select_option",control:context.controls.first(where:{$0.id==idx}),context:context,value:value),
                      !AppPreferencesStore.holdsForReview(label.text),!AppPreferencesStore.holdsForReview(value),
                      !Task.isCancelled,!UserTakeover.paused,generation==UserTakeover.pauseGeneration,
                      (try? Desktop.current())==win else {
                    return RunResult(succeeded:false,message:"The requested popup or option was not independently authorized.",activeWindow:activeWindow)
                }
                do {
                    let changed=try await Desktop.selectReviewedPopupOption(label,text:value,in:win)
                    guard !Task.isCancelled,!UserTakeover.paused,generation==UserTakeover.pauseGeneration,(try? Desktop.current())==win else {
                        return RunResult(succeeded:false,message:"The popup operation was interrupted.",activeWindow:activeWindow)
                    }
                    if protectedToggles.hasBaseline,let live=activeWindow,let after=try? await Desktop.controls(in:live),!protectedChanges(live,after).isEmpty {
                        return RunResult(succeeded:false,message:"A protected checkbox changed after the popup operation. Further actions stopped.",activeWindow:activeWindow)
                    }
                    if changed {dispatched += 1}
                    completion.verified()
                    if literalSequence != nil {_ = literalSequence?.advance(verified:true)}
                    history.append("step \(step): verified explicit popup assignment \(label.text.debugDescription) = \(value.debugDescription)")
                    Timings.event("planner_popup_selection_verified")
                    record?("select",activeWindow)
                } catch {
                    return RunResult(succeeded:false,message:"Could not verify the requested option in the native popup. No unverified selection was accepted.",activeWindow:activeWindow)
                }

            case "fill":
                guard let idx = action.id, idx >= 1, idx <= indexedLabels.count,
                      let text = action.text, let win = activeWindow else {
                    history.append("step \(step): fill unavailable")
                    continue
                }
                let target = indexedLabels[idx - 1]
                if requiredCommitVerb != nil && action.submit {
                    return RunResult(succeeded:false,message:"The final commit must be separate from the field edit.",activeWindow:activeWindow)
                }
                guard target.isEditableTarget, target.actionRole != nil else {
                    history.append("step \(step): fill target is not an editable native control")
                    continue
                }
                if guideMode { return RunResult(succeeded: true, message: "Guide mode: edit \(target.text).", activeWindow: activeWindow) }
                do {
                    guard !Task.isCancelled, generation == UserTakeover.pauseGeneration,
                          !UserTakeover.paused, (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    let refreshed = try await Desktop.labels(in: win, mode: .fast)
                    guard let fresh = AgentObservation.revalidate(target, candidates: refreshed) else { throw WorkflowError.expired }
                    guard !Task.isCancelled, generation == UserTakeover.pauseGeneration,
                          !UserTakeover.paused, (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    let changed = try await Desktop.fillReviewedField(fresh, text: text, replace: true, submit: action.submit, in: win)
                    if protectedToggles.hasBaseline,let live=activeWindow,let after=try? await Desktop.controls(in:live),!protectedChanges(live,after).isEmpty {
                        return RunResult(succeeded:false,message:"A protected checkbox changed after the field edit. Further actions stopped.",activeWindow:activeWindow)
                    }
                    if changed || action.submit { dispatched += 1 }
                    completion.verified(action.submit)
                    if literalSequence != nil {
                        guard !Task.isCancelled, !UserTakeover.paused, generation==UserTakeover.pauseGeneration else {
                            return RunResult(succeeded:false,message:"The local sequence was interrupted after a verified field edit.",activeWindow:activeWindow)
                        }
                        _ = literalSequence?.advance(verified:true)
                    }
                    if changed && !action.submit { verifiedEditWindow = win }
                    if FieldAuthorization.assignments(goal,windows:scopeWindows,verifiedRow:verifiedRow).contains(where:{normalize($0.label)==normalize(target.text) && $0.value==text}) {
                        // This literal was already supplied by the user. A
                        // verified write is evidence, not a model claim.
                        history.append("step \(step): verified explicit assignment \(target.text.debugDescription) = \(text.debugDescription); do not overwrite it unless the user explicitly requests another value")
                    } else {
                        history.append("step \(step): verified field \(target.text) holds the requested value; move to the remaining subgoal")
                    }
                    Timings.event(changed ? "planner_fill_verified" : "planner_fill_already_matches")
                    record?("fill", activeWindow)
                    // Independent read-back is a complete proof only for an
                    // entire standalone assignment, not unfinished workflows.
                    if literalSequence == nil, !action.submit,
                       let requested=FieldAuthorization.standaloneAssignment(goal),
                       normalize(requested.label)==normalize(fresh.text), requested.value==text,
                       !Task.isCancelled,!UserTakeover.paused,generation==UserTakeover.pauseGeneration,
                       (try? Desktop.current())==win,
                       let live=try? await Desktop.controls(in:win),
                       !Task.isCancelled,!UserTakeover.paused,generation==UserTakeover.pauseGeneration,
                       (try? Desktop.current())==win {
                        let exact=live.filter{$0.isEditableTarget && $0.actionRole != nil && normalize($0.text)==normalize(requested.label)}
                        if exact.count==1, Desktop.reviewedFieldMatches(exact[0],text:requested.value,in:win)==true {
                            Timings.event("planner_standalone_assignment_verified")
                            return RunResult(succeeded:true,message:"Verified the requested field value.",activeWindow:win)
                        }
                    }
                    let fillKey = "fill:\(AgentObservation.actionKey(target, windowID: win.id)):\(text.hashValue)"
                    if loopGuard.record(actionKey: fillKey, changed: changed) {
                        return RunResult(succeeded: false, message: "The requested field was already filled; the remaining task did not advance.", activeWindow: activeWindow)
                    }
                } catch {
                    if let live = try? Desktop.current(), live.pid != win.pid {
                        highlight(nil)
                        Timings.event("planner_unexpected_application_switch")
                        return RunResult(succeeded: false,
                                         message: "The target application unexpectedly lost focus. No further actions were executed.",
                                         activeWindow: live)
                    }
                    history.append("step \(step): fill failed: \(error.localizedDescription); do not assume the text was entered")
                    Timings.event("planner_fill_failed")
                    let fillKey = "fill:\(AgentObservation.actionKey(target, windowID: win.id)):\(text.hashValue)"
                    if loopGuard.record(actionKey: fillKey, changed: false) {
                        return RunResult(succeeded: false, message: "The editor could not verify the requested value.", activeWindow: activeWindow)
                    }
                }

            case "type":
                guard let text = action.text, !text.isEmpty, let win = activeWindow else {
                    history.append("step \(step): type skipped (no text or window)")
                    continue
                }
                if requiredCommitVerb != nil && action.submit {
                    return RunResult(succeeded:false,message:"The final commit must be separate from typing.",activeWindow:activeWindow)
                }
                if guideMode {
                    return RunResult(succeeded: true, message: "Guide mode: type “\(text)”.", activeWindow: activeWindow)
                }
                progress("Typing…")
                do {
                    guard (try? Desktop.current()) == win else { throw WorkflowError.expired }
                    let live = win
                    guard generation == UserTakeover.pauseGeneration, !UserTakeover.paused else { throw WorkflowError.expired }
                    try await Desktop.typeVerified(text, submit: action.submit, in: live)
                    try? await Task.sleep(for: .milliseconds(350))
                    history.append("step \(step): verified typed text\(action.submit ? " + Enter sent" : "")")
                    if !action.submit { verifiedEditWindow = win }
                    dispatched += 1
                    completion.verified(action.submit)
                    record?("type", activeWindow)
                } catch {
                    if let live = try? Desktop.current(), live.pid != win.pid {
                        highlight(nil)
                        Timings.event("planner_unexpected_application_switch")
                        return RunResult(succeeded: false,
                                         message: "The target application unexpectedly lost focus. No further actions were executed.",
                                         activeWindow: live)
                    }
                    history.append("step \(step): type failed: \(error.localizedDescription)")
                }

            case "shortcut":
                if requiredCommitVerb=="save",let keys=action.keys,["cmd+s","command+s","cmds","commands","⌘s"].contains(normalize(keys)) {
                    return RunResult(succeeded:false,message:"The final Save requires a verifiable native control rather than an unverified shortcut.",activeWindow:activeWindow)
                }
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
                    if let live = try? Desktop.current(), live.pid != win.pid {
                        highlight(nil)
                        Timings.event("planner_unexpected_application_switch")
                        return RunResult(succeeded: false,
                                         message: "The action changed to another application unexpectedly. No further actions were executed.",
                                         activeWindow: live)
                    }
                    activeWindow = (try? Desktop.current()) ?? activeWindow
                    if generation == UserTakeover.pauseGeneration, !UserTakeover.paused,
                       await observedTransition(from: win, labels: indexedLabels, digest: visualDigest),
                       generation == UserTakeover.pauseGeneration, !UserTakeover.paused {
                        completion.verified()
                        dispatched += 1
                    }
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
                    let pace:Bool
                    if case .scroll(let requestedUp,let amount)=Intent.parse(activeGoal) {
                        pace = requestedUp==up && amount.paced
                    } else { pace=false }
                    try await Desktop.perform(.scroll(up: up, lines: lines, paced:pace), in: live)
                    try? await Task.sleep(for: .milliseconds(300))
                    if generation == UserTakeover.pauseGeneration, !UserTakeover.paused,
                       await observedTransition(from: win, labels: indexedLabels, digest: visualDigest),
                       generation == UserTakeover.pauseGeneration, !UserTakeover.paused {
                        completion.verified()
                        dispatched += 1
                    }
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
                    if let win = activeWindow, verifiedEditWindow == win,
                       (try? Desktop.current()) == win {
                        verifiedEditWindow = nil
                        try await Desktop.perform(.shortcut(.commandZ), in: win)
                        history.append("step \(step): undid last step")
                    } else {
                        history.append("step \(step): undo skipped (no prior dispatched action in this task or target window changed)")
                        return RunResult(succeeded: false, message: "No verified preceding action can be undone in this task.", activeWindow: activeWindow)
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
        if literalSequence?.isComplete == true, !Task.isCancelled {
            if requiredCommitVerb != nil && !confirmedCommit {
                return RunResult(succeeded:false,message:"The final commit could not be independently confirmed.",activeWindow:activeWindow)
            }
            return RunResult(succeeded:true,message:"Verified all requested local operations.",activeWindow:activeWindow)
        }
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
