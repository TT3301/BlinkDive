import BlinkDiveMobileCore
import EventKit
import FoundationModels
import SwiftUI

@MainActor
final class PhoneTasks: ObservableObject {
    enum Review: Equatable { case path(PhonePlan), reminder(String) }
    @Published var draft = "" {
        didSet { if draft != oldValue, !preservingDraft { reset() } }
    }
    @Published private(set) var review: Review?
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var evidence = ""
    @Published private(set) var timing = ""
    @Published private(set) var scene: PhoneScene?
    let device = DeviceControl.shared
    @Published private(set) var issue = false
    @Published private(set) var running = false

    private var work: Task<Void, Never>?
    private var preservingDraft = false
    private(set) var generation = UUID()
    @Published private(set) var totalSteps = 0
    private var backgroundID = UIBackgroundTaskIdentifier.invalid
    private var controlsPhone = false
    @Published private(set) var deviceFailure: Int?
    private var submitted = false
    private var origin: UUID?
    private var requestText = ""
    private var failedPlan: PhonePlan?
    private var stoppedStep = 0
    private let store = EKEventStore()

    private func endBackgroundTime() {
        if backgroundID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundID)
            backgroundID = .invalid
        }
    }

    private func release() {
        if controlsPhone && device.busy { device.cancel() }
        controlsPhone = false
        AppState.shared.liveActivity.end(only: .phone)
        totalSteps = 0
        running = false
        busy = false
        submitted = false
        work = nil
        endBackgroundTime()
    }

    func reset() {
        generation = UUID()
        work?.cancel()
        release()
        review = nil
        origin = nil
        issue = false
        deviceFailure = nil
        evidence = ""
        status = ""
        timing = ""
        scene = nil
        failedPlan = nil
        stoppedStep = 0
        requestText = ""
    }

    func stop() {
        let request = origin
        let mayHaveRun = submitted
        reset()
        issue = true
        status = mayHaveRun ? "Stopped waiting. Check the phone before repeating any step." : "Stopped"
        if let request {
            AppState.shared.recordPhoneReceipt(request, status: status, evidence: "", failed: true)
        }
    }

    func prepare(_ request: String, requestID: UUID? = nil) {
        guard !running else { return }
        reset()
        draft = request.trimmingCharacters(in: .whitespacesAndNewlines)
        requestText = draft
        origin = requestID
        guard !draft.isEmpty, draft.utf16.count <= 500 else { status = "Name the app, controls and final visible text."; issue = true; return }
        if LiveNavigation.mentionsSerial(draft) {
            status = "Ask for the serial number with BlinkDive Live."
            issue = true
            return
        }
        if let name = PersonalRequest.reminder(draft) { review = .reminder(name); return }
        if let plan = PhonePlan.local(draft) { review = .path(plan); return }
        guard #available(iOS 26, *), SystemLanguageModel.default.isAvailable else {
            status = PhoneIssue.unavailable.localizedDescription
            issue = true
            return
        }
        let token = generation
        busy = true
        status = "Planning on this iPhone…"
        work = Task {
            guard token == generation, !Task.isCancelled else { return }
            do {
                let uiLanguage = Locale.preferredLanguages.first ?? Locale.current.identifier
                let session = LanguageModelSession(instructions: PhonePlan.instructions + "\nDevice UI locale: " + uiLanguage)
                let result = try await session.respond(to: draft)
                guard token == generation, !Task.isCancelled else { return }
                let plan = try PhonePlan.decode(result.content)
                guard !LiveNavigation.mentionsSerial(plan.expected) else { throw PhoneIssue.invalid }
                review = .path(plan)
                status = ""
            } catch {
                guard token == generation else { return }
                issue = true
                status = PhoneIssue.invalid.localizedDescription
            }
            busy = false
            work = nil
            // A newer Talk or PC session may already own the Island.
            if AppState.shared.liveActivity.surface == .phone { AppState.shared.updatePhoneReview() }
        }
    }

    var canRevise: Bool { scene != nil && failedPlan != nil && !busy && !running }

    /// Plan a correction from the bounded control scene captured when the last
    /// reviewed task stopped. The correction is only a new preview here; it
    /// cannot run until the owner approves the exact replacement steps.
    func revise() {
        guard let visible = scene, let failed = failedPlan, canRevise else { return }
        let original = requestText.isEmpty ? draft : requestText
        let completed = stoppedStep
        reset()
        requestText = original
        preservingDraft = true
        draft = original
        preservingDraft = false
        guard #available(iOS 26, *), SystemLanguageModel.default.isAvailable else {
            status = PhoneIssue.unavailable.localizedDescription
            issue = true
            return
        }
        let token = generation
        busy = true
        status = "Planning a correction on this iPhone…"
        work = Task {
            guard token == generation, !Task.isCancelled else { return }
            do {
                let uiLanguage = Locale.preferredLanguages.first ?? Locale.current.identifier
                let prompt = PhonePlan.correctionPrompt(original: original, failed: failed,
                                                        completed: completed, scene: visible)
                let session = LanguageModelSession(instructions: PhonePlan.instructions + "\nDevice UI locale: " + uiLanguage)
                let result = try await session.respond(to: prompt)
                guard token == generation, !Task.isCancelled else { return }
                let plan = try PhonePlan.decode(result.content)
                guard plan.steps.first?.value == failed.steps.first?.value,
                      !LiveNavigation.mentionsSerial(plan.expected) else { throw PhoneIssue.invalid }
                review = .path(plan)
                status = ""
            } catch {
                guard token == generation else { return }
                issue = true
                status = PhoneIssue.invalid.localizedDescription
            }
            busy = false
            work = nil
        }
    }

    func confirm(_ reviewID: UUID) {
        guard generation == reviewID, let review, !device.busy else { return }
        begin(review)
    }

    private func begin(_ action: Review) {
        let app = AppState.shared
        guard !busy, app.selectedTab == .phone, UIApplication.shared.applicationState == .active else { return }
        guard !app.isSendingDesktopCommand else {
            issue = true
            status = "A command is already being sent."
            return
        }
        let requestID = origin
        let originalRequest = requestText
        app.stopAllVoiceAndActions()
        reset()
        requestText = originalRequest
        origin = requestID
        let token = generation
        busy = true
        running = true
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Finish reviewed iPhone task") { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.stop()
            }
        }
        work = Task {
            guard token == generation, !Task.isCancelled else { return }
            defer {
                if token == generation {
                    if let origin {
                        app.recordPhoneReceipt(origin, status: status, evidence: evidence, failed: issue)
                    }
                    origin = nil
                    release()
                }
            }
            do {
                guard UIApplication.shared.applicationState == .active else { throw CancellationError() }
                switch action {
                case .reminder(let title):
                    status = "Checking Reminders access…"
                    guard try await store.requestFullAccessToReminders() else { throw PhoneIssue.rejected }
                    guard generation == token, !Task.isCancelled else { return }
                    guard let calendar = store.defaultCalendarForNewReminders() else { throw PhoneIssue.rejected }
                    let reminder = EKReminder(eventStore: store)
                    reminder.calendar = calendar
                    reminder.title = title
                    submitted = true
                    try store.save(reminder, commit: true)
                    let id = reminder.calendarItemIdentifier
                    guard let saved = store.calendarItem(withIdentifier: id) as? EKReminder,
                          saved.calendar.calendarIdentifier == calendar.calendarIdentifier,
                          saved.title == title else { throw PhoneIssue.timeout }
                    evidence = title
                    status = "Reminder saved and verified"
                case .path(let plan):
                    guard !device.busy else { throw PhoneIssue.busy }
                    controlsPhone = true
                    status = "Running approved steps…"
                    totalSteps = plan.steps.count
                    showProgress(0)
                    let start = ProcessInfo.processInfo.systemUptime
                    submitted = true
                    let receipt = try await device.execute(plan) { [weak self] index in
                        guard let self, token == self.generation, self.running else { return }
                        self.showProgress(index + 1)
                    }
                    guard token == generation, !Task.isCancelled else { return }
                    let total = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    if let steps = receipt.stepMilliseconds, !steps.isEmpty {
                        timing = "\(total) ms · " + steps.map(String.init).joined(separator: "/") + " ms/step"
                    } else {
                        timing = "\(total) ms"
                    }
                    evidence = device.result
                    status = receipt.returned ? "Verified on screen" : "Verified. Return to BlinkDive manually."
                }
            } catch {
                guard generation == token else { return }
                issue = true
                if error is CancellationError {
                    status = submitted ? "Stopped waiting. Check the phone before repeating any step." : "Stopped"
                } else if case .reminder = action {
                    status = submitted ? "Check Reminders before retrying." : "Allow Reminders access in Settings."
                } else {
                    deviceFailure = device.failure
                    if case .path(let plan) = action, let visible = device.scene {
                        scene = visible
                        failedPlan = plan
                        stoppedStep = device.stoppedStep
                    }
                    status = submitted && device.failure == nil ? PhoneIssue.timeout.localizedDescription :
                        ((error as? PhoneIssue) ?? .disconnected).localizedDescription
                }
            }
        }
    }

    private func showProgress(_ step: Int) {
        let app = AppState.shared
        app.liveActivity.update(surface: .phone, phase: .running, headline: app.localized("iPhone tasks"),
                                detail: app.localized(status), connectionLabel: "BlinkDive",
                                openLabel: app.localized("Open"), stopLabel: app.localized("Stop"),
                                stepIndex: step, totalSteps: totalSteps)
    }
}

struct PhoneDesk: View {
    @EnvironmentObject private var app: AppState
    @EnvironmentObject private var tasks: PhoneTasks
    @FocusState private var typing: Bool
    @ObservedObject private var device = DeviceControl.shared
    @State private var setup = false
    @Environment(\.scenePhase) private var scene
    @Environment(\.locale) private var locale

    @ViewBuilder private func reviewActions(_ review: PhoneTasks.Review, id: UUID) -> some View {
        HStack(spacing: 12) {
            Button("Cancel", role: .cancel) { if tasks.generation == id { tasks.reset() } }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("phone.cancel")
            if case .path = review, !device.verified {
                Button { setup = true } label: {
                    Text("Set up and test cross-app control").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("phone.configure")
            } else {
                Button { tasks.confirm(id) } label: {
                    Label("Run approved steps", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(tasks.busy || device.busy)
                .accessibilityIdentifier("phone.run")
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    if tasks.review == nil {
                        Section {
                            Button { typing = false; setup = true } label: {
                                HStack {
                                    Image(systemName: device.verified ? "checkmark.seal.fill" : "slider.horizontal.3")
                                        .foregroundStyle(.teal)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Device setup").font(.headline)
                                        Text(device.verified ? "Control verified" : "Set up and test cross-app control")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                                }
                            }
                            .disabled(tasks.busy)
                            .accessibilityIdentifier("phone.setup")
                        }
                        Section {
                            TextField("What should your iPhone do?", text: $tasks.draft, axis: .vertical)
                                .lineLimit(2...6).focused($typing).disabled(tasks.busy)
                            HStack {
                                Button {
                                    typing = false
                                    app.showTaskSetup = true
                                } label: { Label("BlinkDive Live", systemImage: "waveform") }
                                .disabled(tasks.busy)
                                Spacer()
                                if tasks.busy {
                                    Button("Stop", role: .destructive) { tasks.stop() }
                                } else {
                                    Button("Preview") {
                                        typing = false
                                        tasks.prepare(tasks.draft)
                                    }
                                    .disabled(tasks.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                            .buttonStyle(.bordered)
                        } footer: {
                            Text("Use exact labels for a fast local plan. Other requests need Apple Intelligence.")
                        }
                    } else {
                        Section {
                            Text(tasks.draft).font(.headline)
                        }
                    }
                    if !tasks.status.isEmpty {
                        Section {
                            if tasks.running && tasks.totalSteps > 0 {
                                ProgressView(value: Double(device.step), total: Double(tasks.totalSteps)) {
                                    Text("\(device.step)/\(tasks.totalSteps)").monospacedDigit()
                                }
                                .accessibilityIdentifier("phone.progress")
                            }
                            HStack {
                                if tasks.busy { ProgressView() }
                                else { Image(systemName: tasks.issue ? "exclamationmark.circle" : "checkmark.circle.fill")
                                    .foregroundStyle(tasks.issue ? Color.orange : Color.green) }
                                Text(LocalizedStringKey(tasks.status))
                                Spacer()
                                if !tasks.timing.isEmpty { Text(tasks.timing).font(.caption.monospacedDigit()) }
                            }
                            if tasks.issue, let code = tasks.deviceFailure {
                                Text(DeviceSetup.explanation(code, chinese: locale.language.languageCode?.identifier == "zh"))
                                    .font(.callout).foregroundStyle(.orange)
                            }
                            if tasks.canRevise, let visible = tasks.scene {
                                Button("Plan correction from visible screen") { tasks.revise() }
                                    .buttonStyle(.borderedProminent)
                                    .accessibilityIdentifier("phone.revise")
                                Text("Visible controls captured when it stopped:")
                                    .font(.caption).foregroundStyle(.secondary)
                                ForEach(Array(visible.elements.prefix(4).enumerated()), id: \.offset) { _, element in
                                    Text("\(element.kind) · \(element.label)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Text("Control details stay on this iPhone; visible text is included only when labels are missing.")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            if !tasks.evidence.isEmpty { Text(tasks.evidence).textSelection(.enabled).accessibilityIdentifier("phone.evidence") }
                        }
                    }
                    if let review = tasks.review {
                        Section("Review") {
                            switch review {
                            case .reminder(let title):
                                LabeledContent("Add reminder", value: title)
                                Text("Title only, in the default list. No alert or date.").font(.footnote)
                            case .path(let plan):
                                ForEach(plan.steps.indices, id: \.self) { i in
                                    let step = plan.steps[i]
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(LocalizedStringKey(step.kind.title)).font(.caption).foregroundStyle(.secondary)
                                        if let field = step.field { Text(field).bold() }
                                        Text(step.value).fixedSize(horizontal: false, vertical: true)
                                        if step.kind == .tap_at, let x = step.x, let y = step.y {
                                            HStack(spacing: 4) {
                                                Text("Normalized screen point")
                                                Text("\(x), \(y)").monospaced()
                                            }
                                            .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                LabeledContent("Verify", value: plan.expected)
                                Text("BlinkDive Runner will execute only these steps. Stop cannot undo actions already sent.").font(.footnote)
                            }
                        }
                    }
                    if !tasks.busy && tasks.review == nil {
                        Section("Try a task") {
                            ForEach(["Add reminder Buy milk", "Check iOS version", "Open Settings, tap General, tap About, verify Model Name"], id: \.self) { name in
                                Button(app.localized(name)) { tasks.prepare(app.localized(name)) }
                                    .accessibilityIdentifier("example." + name)
                            }
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                if let review = tasks.review {
                    reviewActions(review, id: tasks.generation)
                }
            }
            .padding(.bottom, TideDock.reservedHeight)
            .background(Color(uiColor: .systemGroupedBackground))
            .sheet(isPresented: $setup) { DeviceSetup(device: device) }
            .onChange(of: scene) { _, phase in if phase == .active { device.resumed() } }
            .navigationTitle("iPhone tasks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Save as Skill", systemImage: app.skills.contains("phone: " + tasks.draft) ? "heart.fill" : "heart") {
                        app.toggleSkill("phone: " + tasks.draft)
                    }.disabled(tasks.draft.isEmpty)
                }
            }
        }
    }
}

private extension PhonePlan.Step.Kind {
    var title: String {
        switch self {
        case .launch: "Open app"
        case .tap: "Tap"
        case .scroll_to: "Scroll to"
        case .type: "Type"
        case .swipe: "Swipe"
        case .wait: "Wait"
        case .tap_at: "Tap coordinate"
        }
    }
}
