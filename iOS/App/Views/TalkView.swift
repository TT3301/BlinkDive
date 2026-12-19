import BlinkDiveMobileCore
import SwiftUI

struct TalkView: View {
    @EnvironmentObject private var app: AppState
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSkills = false
    @State private var setup = false
    @State private var followAnswer = true

    private var draft: String { app.draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    private var compact: Bool { typeSize.isAccessibilitySize || height == .compact }
    private var atShore: Bool { app.voiceEngine.messages.isEmpty }
    private var shoreVisible: Bool {
        atShore && app.selectedTab == .talk && !typing && !showSkills &&
            !app.showTaskSetup && !app.showSettings && !app.showQRScanner
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if app.voiceEngine.messages.isEmpty {
                            VoiceHome(speech: app.speechController)
                        } else {
                            ForEach(app.voiceEngine.messages) { message in
                                MessageBubble(message: message)
                                    .contextMenu {
                                        if message.role == .user {
                                            skillButton(message.text)
                                            Button("Edit Request", systemImage: "pencil") {
                                                app.draft = message.text
                                                typing = true
                                            }
                                        }
                                        Button("Copy", systemImage: "doc.on.doc") {
                                            UIPasteboard.general.string = message.text
                                        }
                                    }
                            }
                        }
                        if app.voiceEngine.failedQuestion != nil {
                            HStack {
                                Button("Try Again") { app.retryFailedQuestion() }
                                    .buttonStyle(.bordered)
                                    .disabled(!app.isReadyForQuestions)
                                Button("Assistant settings") { app.showSettings = true }
                            }
                            .controlSize(.large)
                        }
                        if !app.partialAnswer.isEmpty {
                            Text(app.partialAnswer)
                                .textSelection(.enabled)
                                .accessibilityIdentifier("talk.streaming")
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if app.needsControlSetup {
                            Button("Device setup") {
                                app.stopAllVoiceAndActions()
                                setup = true
                            }.buttonStyle(.borderedProminent)
                        }
                        if let action = app.phoneAction {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(action.value).font(.headline)
                                HStack {
                                    Button(LocalizedStringKey(action.title)) { app.openPhoneAction() }
                                        .buttonStyle(.borderedProminent)
                                    if app.draft.isEmpty {
                                        Button("Edit Request", systemImage: "pencil") {
                                            app.editPhoneAction()
                                            typing = true
                                        }
                                        .labelStyle(.iconOnly)
                                        .frame(minWidth: 44, minHeight: 44)
                                    }
                                    Button("Cancel") { app.dismissPhoneAction() }
                                        .frame(minHeight: 44)
                                }
                                .controlSize(.large)
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(20)
                }
                .scrollDismissesKeyboard(.interactively)
                .simultaneousGesture(DragGesture(minimumDistance: 15).onChanged { value in
                    if value.translation.height > 0 { followAnswer = false }
                })
                .overlay(alignment: .bottomTrailing) {
                    if !followAnswer && !atShore {
                        Button {
                            followAnswer = true
                            withAnimation(reduceMotion ? nil : .smooth(duration: 0.23)) {
                                scroll.scrollTo("end", anchor: .bottom)
                            }
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.headline)
                                .frame(width: 46, height: 46)
                                .background(.regularMaterial, in: Circle())
                        }
                        .accessibilityLabel("Jump to latest reply")
                        .accessibilityIdentifier("talk.latest")
                        .padding(.trailing, 16)
                        .padding(.bottom, 8)
                    }
                }
                .onChange(of: app.selectedTab) { _, tab in
                    if tab == .talk && followAnswer { scroll.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: app.partialAnswer) { _, answer in
                    if followAnswer && !answer.isEmpty { scroll.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: app.voiceEngine.messages.count) { _, _ in
                    if atShore || app.voiceEngine.messages.last?.role == .user { followAnswer = true }
                    guard followAnswer else { return }
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.23)) {
                        scroll.scrollTo("end", anchor: .bottom)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if atShore && !app.voiceTaskActive && !typing && !compact { suggestions }
                    composer
                }
                .padding(.bottom, TideDock.reservedHeight)
            }
            .background {
                TalkOcean(speech: app.speechController, listening: app.voiceTaskActive, paused: reduceMotion || !shoreVisible)
                    .ignoresSafeArea()
                    .overlay {
                        if !atShore || compact {
                            Color(.systemBackground).opacity(0.83).ignoresSafeArea()
                        }
                    }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationTitle("BlinkDive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { ConnectionStatusPill() }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 5) {
                        Image("Bird").renderingMode(.template)
                            .resizable().scaledToFit().frame(width: 24)
                        Text("BlinkDive").font(.headline)
                    }
                    .foregroundStyle(.primary)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !app.voiceEngine.messages.isEmpty {
                        Button("New Chat", systemImage: "square.and.pencil") {
                            app.clearChat()
                            app.draft = ""
                        }
                    }
                    Button("Skills", systemImage: "bookmark") { showSkills = true }
                }
            }
            .onChange(of: typing) { _, focused in
                if focused { app.prepareForQuestion() }
            }
            .sheet(isPresented: $showSkills) { skills }
            .sheet(isPresented: $setup) { DeviceSetup(device: app.phone.device) }
        }
    }

    private var suggestions: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(app.skills.prefix(3), id: \.self) { text in
                    suggestion(text, icon: "bookmark.fill")
                }
                ForEach(examples, id: \.text) { example in
                    suggestion(example.text, icon: example.icon)
                }
            }
            .padding(.horizontal, 18)
        }
        .scrollIndicators(.hidden)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var examples: [(text: String, icon: String)] {
        var prompts = [
            (app.localized("Find coffee in Maps"), "map"),
            (app.localized("Search for live music tonight"), "safari")
        ]
        if app.isReadyForQuestions {
            prompts.append((app.localized("What can I cook with eggs and rice?"), "sun.max"))
        }
        let unused = prompts.filter { !app.skills.contains($0.0) }
        return Array(unused.prefix(max(0, 3 - app.skills.count)))
    }

    private func suggestion(_ text: String, icon: String) -> some View {
        Button {
            submit(text)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(.secondary)
                Text(text).lineLimit(2).multilineTextAlignment(.leading)
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 16)
            .frame(minHeight: 46)
            .background(.regularMaterial, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { skillButton(text) }
    }

    private func skillButton(_ text: String) -> some View {
        let saved = app.skills.contains(text)
        return Button(saved ? "Remove Skill" : "Save as Skill", systemImage: saved ? "bookmark.slash" : "bookmark") {
            app.toggleSkill(text)
        }
    }

    private var skills: some View {
        NavigationStack {
            List {
                if !draft.isEmpty {
                    Section("Current request") { skillButton(draft) }
                }
                Section {
                    ForEach(app.skills, id: \.self) { text in
                        Button(text) {
                            showSkills = false
                            submit(text)
                        }
                        .foregroundStyle(.primary)
                    }
                    .onDelete { app.skills.remove(atOffsets: $0) }
                } footer: {
                    Text("Hold a message in Talk, then tap Save as Skill.")
                }
            }
            .navigationTitle("Skills")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showSkills = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var composer: some View {
        VStack(spacing: 10) {
            if app.voiceEngine.phase != .idle {
                VoiceStatus(speech: app.speechController, engine: app.voiceEngine, atShore: atShore)
                    .padding(.horizontal, 16)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask BlinkDive", text: $app.draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($typing)
                    .padding(.leading, 18)
                    .padding(.vertical, 13)
                if draft.isEmpty {
                    Button {
                        typing = false
                        app.toggleOrInterruptVoice()
                    } label: {
                        Image(systemName: app.voiceEngine.phase == .listening ? "waveform" : "mic.fill")
                            .frame(width: 46, height: 46)
                            .background(Color(uiColor: .label), in: Circle())
                            .foregroundStyle(Color(.systemBackground))
                    }
                    .accessibilityIdentifier("talk.mic")
                    .accessibilityLabel(micLabel)
                } else {
                    Button {
                        if submit(draft) { app.draft = "" }
                    } label: {
                        Image(systemName: "arrow.up").font(.title3.bold())
                            .frame(width: 46, height: 46)
                            .background(Color.accentColor, in: Circle())
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("talk.send")
                }
            }
            .padding(4)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 27))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background { if !atShore { Rectangle().fill(.bar) } }
    }

    private var micLabel: LocalizedStringKey {
        guard app.voiceTaskActive else { return "Speak" }
        if app.voiceEngine.phase == .listening {
            return app.voiceEngine.liveTranscript.isEmpty ? "Stop" : "Finish speaking"
        }
        return "Interrupt"
    }

    @discardableResult
    private func submit(_ request: String) -> Bool {
        typing = false
        return app.sendTypedMessage(request)
    }
}

private struct VoiceStatus: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var speech: SpeechController
    let engine: VoiceTurnEngine
    let atShore: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            if engine.phase == .listening {
                Image(systemName: "waveform")
                    .foregroundStyle(.red)
                    .scaleEffect(reduceMotion ? 1 : 1 + speech.normalizedAudioLevel * 0.4)
                if atShore {
                    Text("Voice task")
                } else if let preparation = speech.preparation {
                    Text(LocalizedStringKey(preparation))
                } else if engine.liveTranscript.isEmpty {
                    Text("Listening…")
                } else {
                    Text(engine.liveTranscript).lineLimit(3)
                }
            } else {
                if engine.phase == .running {
                    Label(app.liveStep, systemImage: "iphone.gen3").accessibilityIdentifier("live.step")
                } else if app.partialAnswer.isEmpty {
                    Text(engine.phase == .speaking ? "Speaking…" : "Thinking…")
                } else {
                    Label("Receiving reply…", systemImage: "text.alignleft")
                }
            }
            Spacer()
            Button("Stop") { app.stopAllVoiceAndActions() }
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("talk.stop")
        }
        .font(.subheadline)
    }
}

private struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 44) }
            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 4) {
                Text(message.text)
                    .font(.body)
                    .foregroundStyle(foregroundColor)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(backgroundColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .textSelection(.enabled)

                if let badge = message.modeBadge, message.role == .assistant {
                    Text(badge)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
            }
            if message.role != .user { Spacer(minLength: 44) }
        }
    }

    private var foregroundColor: Color {
        switch message.role {
        case .user: return .white
        case .assistant: return .primary
        case .system: return .red
        }
    }

    private var backgroundColor: Color {
        switch message.role {
        case .user: return .blue
        case .assistant: return Color(.secondarySystemBackground)
        case .system: return Color.red.opacity(0.12)
        }
    }
}
