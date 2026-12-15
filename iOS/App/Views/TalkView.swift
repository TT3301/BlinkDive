import BlinkDiveMobileCore
import SwiftUI

struct TalkView: View {
    @EnvironmentObject private var app: AppState
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSkills = false
    @State private var followAnswer = true

    private var draft: String { app.draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if app.voiceEngine.messages.isEmpty {
                            suggestions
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
                        if !app.partialAnswer.isEmpty {
                            Text(app.partialAnswer)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let action = app.phoneAction {
                            VStack(alignment: .leading, spacing: 12) {
                                Text(action.value).font(.headline)
                                HStack {
                                    Button(action.title) { app.openPhoneAction() }
                                        .buttonStyle(.borderedProminent)
                                    Button("Cancel") { app.dismissPhoneAction() }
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
                .onChange(of: app.partialAnswer) { _, answer in
                    if followAnswer && !answer.isEmpty { scroll.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: app.voiceEngine.messages.count) { _, _ in
                    if app.voiceEngine.messages.last?.role == .user { followAnswer = true }
                    guard followAnswer else { return }
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.23)) {
                        scroll.scrollTo("end", anchor: .bottom)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
            .navigationTitle("BlinkDive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { ConnectionStatusPill() }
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
        }
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image("Bird")
                .renderingMode(.template)
                .resizable().scaledToFit().frame(width: 54)
                .accessibilityHidden(true)
            Text("What’s first?")
                .font(.largeTitle.bold())
                .tracking(-0.9)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(app.skills.prefix(3), id: \.self) { text in
                    suggestion(text, icon: "bookmark.fill")
                }
                ForEach(examples, id: \.text) { example in
                    suggestion(example.text, icon: example.icon)
                }
            }
        }
        .padding(.top, 36)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var examples: [(text: String, icon: String)] {
        var prompts = [
            ("Find coffee in Maps", "map"),
            ("Search for live music tonight", "safari")
        ]
        if app.isReadyForQuestions {
            prompts.append(("What can I cook with eggs and rice?", "sun.max"))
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
                Spacer()
                Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.vertical, 14)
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
                VoiceStatus(speech: app.speechController, engine: app.voiceEngine)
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
                    .accessibilityLabel(app.voiceEngine.phase == .listening ? "Finish speaking" : "Speak")
                } else {
                    Button {
                        submit(draft)
                        app.draft = ""
                    } label: {
                        Image(systemName: "arrow.up").font(.title3.bold())
                            .frame(width: 46, height: 46)
                            .background(Color.accentColor, in: Circle())
                            .foregroundStyle(.white)
                    }
                    .accessibilityLabel("Send")
                }
            }
            .padding(4)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 27))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func submit(_ request: String) {
        typing = false
        app.sendTypedMessage(request)
    }
}

private struct VoiceStatus: View {
    @EnvironmentObject private var app: AppState
    @ObservedObject var speech: SpeechController
    let engine: VoiceTurnEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack {
            if engine.phase == .listening {
                Image(systemName: "waveform")
                    .foregroundStyle(.red)
                    .scaleEffect(reduceMotion ? 1 : 1 + speech.normalizedAudioLevel * 0.4)
                Text(speech.preparation ?? (engine.liveTranscript.isEmpty ? "Listening…" : engine.liveTranscript))
                    .lineLimit(3)
            } else {
                if app.partialAnswer.isEmpty {
                    Text(engine.phase == .speaking ? "Speaking…" : "Thinking…")
                }
            }
            Spacer()
            Button("Stop") { app.stopAllVoiceAndActions() }
                .frame(minHeight: 44)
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
