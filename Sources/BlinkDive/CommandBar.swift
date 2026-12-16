import SwiftUI

@MainActor
struct CommandBar: View {
    @ObservedObject var session: Session
    let dismiss: () -> Void
    let resize: (CGSize) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var typing: Bool

    private var active: Bool { session.active }
    private var accent: Color { session.listening ? .teal : .accentColor }

    private var microphone: some View {
        Button(action: session.toggleVoice) {
            Image(systemName: session.listening ? "waveform" : "mic")
                .symbolEffect(.variableColor, isActive: session.listening && !reduceMotion)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(session.listening ? Color.teal : Color.primary)
                .frame(width: 28, height: 30)
        }
        .keyboardShortcut("d", modifiers: .command)
        .help(session.listening ? "Finish speaking" : "Speak a command (⌘D)")
        .accessibilityLabel(session.listening ? "Finish speaking" : "Speak a command")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if session.tracking {
                    Image(systemName: "scope").foregroundStyle(.teal)
                    Text(session.status).monospacedDigit().lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Button { session.edit("") } label: {
                        Image(systemName: "pencil").font(.system(size: 16)).frame(width: 28, height: 30)
                    }
                    .keyboardShortcut("e", modifiers: .command)
                    .help("Stop and change command (⌘E)")
                    .accessibilityLabel("Stop and change command")
                } else {
                    TextField("What should I do?", text: Binding(get: { session.text }, set: { value in
                        // AppKit can echo a programmatic field update back to the binding.
                        if value != session.text { session.edit(value) }
                    }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 16))
                        .focused($typing)
                        .onAppear { typing = true }
                        .onSubmit { session.submit() }
                        .accessibilityLabel("Command")
                    if session.busy { ProgressView().controlSize(.small) }
                }
                microphone
                if active {
                    Button { session.stop() } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 11, weight: .black))
                            .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                            .frame(width: 30, height: 30)
                            .background(Color.primary, in: Circle())
                    }
                    .accessibilityLabel("Stop")
                    .help("Stop (Esc)")
                } else if session.text.isEmpty {
                    Button(action: dismiss) {
                        Image(systemName: "xmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 30, height: 30)
                            .background(.primary.opacity(0.07), in: Circle())
                    }
                    .accessibilityLabel("Hide")
                    .help("Hide (Esc)")
                } else {
                    Button(action: session.submit) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 29))
                            .foregroundStyle(accent)
                    }
                    .accessibilityLabel("Submit command")
                    .help("Submit command (Return)")
                }
            }
            .buttonStyle(.plain)
            .padding(.leading, 18)
            .padding(.trailing, 9)
            .frame(height: 48)
            if !session.tracking && (session.proposal != nil || !session.status.isEmpty) {
                Divider().padding(.horizontal, 14)
                HStack(spacing: 12) {
                    if session.speaking {
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(.teal)
                            .symbolEffect(.variableColor, isActive: !reduceMotion)
                            .accessibilityLabel("Speaking")
                    }
                    Text(session.proposal ?? (!session.heard.isEmpty ? "Heard: \(session.heard)" :
                                                !session.replyCaption.isEmpty ? session.replyCaption : session.status))
                        .font(.system(size: 13, weight: session.proposal == nil ? .regular : .medium))
                        .foregroundStyle(session.proposal == nil ? Color.secondary : Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if session.proposal != nil {
                        let revision = session.proposalRevision
                        Button("Confirm") { session.confirm(revision: revision) }
                            .id(revision)
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .keyboardShortcut(.return, modifiers: .command)
                            .help("Confirm (⌘Return)")
                    }
                }
                .padding(.leading, 18)
                .padding(.trailing, 12)
                .padding(.vertical, 11)
                .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(width: session.tracking ? 330 : 440)
        .fixedSize()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
            .strokeBorder(active ? accent.opacity(0.65) : Color.primary.opacity(0.14),
                          lineWidth: active ? 1.5 : 1))
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: session.proposal != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: active)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: session.tracking)
        .background(GeometryReader { proxy in
            Color.clear.onChange(of: proxy.size, initial: true) { _, size in
                DispatchQueue.main.async { resize(size) }
            }
        })
    }
}
