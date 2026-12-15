import BlinkDiveMobileCore
import SwiftUI

struct TalkView: View {
    @EnvironmentObject private var appState: AppState
    @State private var draftText: String = ""
    @FocusState private var isComposerFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !appState.isReadyForQuestions {
                    setupBanner
                }

                conversationList

                voiceDock
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("BlinkDive")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ConnectionStatusPill()
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !appState.voiceEngine.messages.isEmpty {
                        Button {
                            appState.clearChat()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .accessibilityLabel("New conversation")
                    }
                    Button {
                        appState.showSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Settings")
                }
            }
        }
    }

    private var setupBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: appState.connectionMode == .pairedPC ? "qrcode.viewfinder" : "key.fill")
                .font(.title3)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(appState.connectionMode == .pairedPC ? "Pair with your computer" : "Configure Direct HTTPS API")
                    .font(.subheadline.weight(.semibold))
                Text(appState.connectionMode == .pairedPC
                     ? "Scan the desktop QR code or switch to your own OpenAI-compatible API."
                     : "Enter an HTTPS endpoint, model ID, and API key in Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(appState.connectionMode == .pairedPC ? "Scan" : "Setup") {
                if appState.connectionMode == .pairedPC {
                    appState.showQRScanner = true
                } else {
                    appState.showSettings = true
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .overlay(Divider(), alignment: .bottom)
    }

    private var conversationList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    if appState.voiceEngine.messages.isEmpty && appState.voiceEngine.liveTranscript.isEmpty {
                        emptyState
                    }

                    ForEach(appState.voiceEngine.messages) { message in
                        MessageBubble(message: message)
                            .id(message.id)
                    }

                    if !appState.voiceEngine.liveTranscript.isEmpty {
                        HStack {
                            Spacer(minLength: 48)
                            Text(appState.voiceEngine.liveTranscript)
                                .font(.body)
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.blue.opacity(0.75), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .id("live-transcript")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .onChange(of: appState.voiceEngine.messages.count) { _, _ in
                if let last = appState.voiceEngine.messages.last {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 28)
            VoiceOrbView(
                phase: appState.voiceEngine.phase,
                level: appState.speechController.normalizedAudioLevel,
                size: 108
            ) {
                appState.toggleOrInterruptVoice()
            }
            VStack(spacing: 6) {
                Text("Speak naturally, interrupt anytime")
                    .font(.headline)
                Text("Tap the orb for continuous hands-free voice, or type below. Dynamic Island tracks each turn.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            VStack(spacing: 8) {
                quickPromptChip("What can BlinkDive do on iPhone?")
                quickPromptChip("Explain how TLS pinning protects PC pairing")
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
    }

    private func quickPromptChip(_ text: String) -> some View {
        Button {
            appState.sendTypedMessage(text)
        } label: {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var voiceDock: some View {
        VStack(spacing: 10) {
            if appState.voiceEngine.phase != .idle {
                HStack(spacing: 10) {
                    VoiceOrbView(
                        phase: appState.voiceEngine.phase,
                        level: appState.speechController.normalizedAudioLevel,
                        size: 46
                    ) {
                        appState.toggleOrInterruptVoice()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(phaseLabel)
                            .font(.subheadline.weight(.semibold))
                        Text(phaseHint)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Stop") {
                        appState.stopAllVoiceAndActions()
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 12)
            }

            HStack(spacing: 10) {
                Button {
                    appState.toggleOrInterruptVoice()
                } label: {
                    Image(systemName: voiceButtonIcon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(voiceButtonColor, in: Circle())
                }
                .accessibilityLabel(appState.voiceEngine.phase == .speaking ? "Interrupt and speak" : "Start voice")

                TextField("Ask anything...", text: $draftText, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .focused($isComposerFocused)
                    .submitLabel(.send)
                    .onSubmit { submitDraft() }

                Button {
                    submitDraft()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary.opacity(0.4) : Color.blue)
                }
                .disabled(draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send message")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .padding(.top, 4)
        }
        .background(.bar)
        .overlay(Divider(), alignment: .top)
    }

    private func submitDraft() {
        let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draftText = ""
        isComposerFocused = false
        appState.sendTypedMessage(text)
    }

    private var phaseLabel: String {
        switch appState.voiceEngine.phase {
        case .listening: return "Listening..."
        case .thinking: return "Thinking..."
        case .speaking: return "Speaking"
        case .reviewing: return "Reviewing plan"
        case .running: return "Running steps"
        case .waitingPC: return "Waiting on PC"
        case .idle: return "Ready"
        }
    }

    private var phaseHint: String {
        switch appState.voiceEngine.phase {
        case .listening: return "Pause to send, or say \"Stop\""
        case .thinking: return "Tap orb to interrupt"
        case .speaking: return "Tap orb anytime to interrupt"
        default: return appState.continuousListening ? "Continuous mode on" : "Single-turn mode"
        }
    }

    private var voiceButtonIcon: String {
        switch appState.voiceEngine.phase {
        case .listening: return "waveform"
        case .speaking: return "hand.raised.fill"
        case .thinking: return "ellipsis"
        default: return "mic.fill"
        }
    }

    private var voiceButtonColor: Color {
        switch appState.voiceEngine.phase {
        case .listening: return .red
        case .speaking: return .orange
        case .thinking: return .indigo
        default: return .blue
        }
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
        case .assistant: return Color(.secondarySystemGroupedBackground)
        case .system: return Color.red.opacity(0.12)
        }
    }
}

struct VoiceOrbView: View {
    let phase: VoicePhase
    let level: CGFloat
    let size: CGFloat
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Circle()
                    .fill(orbTint.opacity(0.16))
                    .frame(width: size * (1.0 + level * 0.35), height: size * (1.0 + level * 0.35))
                    .animation(.easeOut(duration: 0.12), value: level)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [orbTint, orbTint.opacity(0.72)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: size, height: size)
                    .shadow(color: orbTint.opacity(0.32), radius: 12, y: 4)

                Image(systemName: iconName)
                    .font(.system(size: size * 0.34, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(phase == .speaking ? "Interrupt and listen" : "Toggle voice conversation")
    }

    private var orbTint: Color {
        switch phase {
        case .listening: return .red
        case .thinking: return .indigo
        case .speaking: return .orange
        default: return .blue
        }
    }

    private var iconName: String {
        switch phase {
        case .listening: return "waveform"
        case .thinking: return "sparkles"
        case .speaking: return "speaker.wave.2.fill"
        default: return "mic.fill"
        }
    }
}
