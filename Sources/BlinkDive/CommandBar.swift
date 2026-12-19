import SwiftUI


final class CommandLayout: ObservableObject {
    @Published var focusRequest = 0
}

private struct NativeCommandField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequest: Int
    let submit: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NativeCommandField
        weak var field: NSTextField?
        private var seenFocusRequest = -1
        private var initialFocusDone = false

        init(parent: NativeCommandField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let field else { return }
            if parent.text != field.stringValue { parent.text = field.stringValue }
        }

        @objc func submitText(_ sender: NSTextField) {
            parent.submit()
        }

        func focusIfNeeded() {
            let shouldFocus = !initialFocusDone || seenFocusRequest != parent.focusRequest
            guard shouldFocus, let field else { return }
            initialFocusDone = true
            seenFocusRequest = parent.focusRequest
            DispatchQueue.main.async { [weak field] in
                guard let field, let window = field.window else { return }
                window.makeFirstResponder(field)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.font = .systemFont(ofSize: 16)
        field.textColor = .labelColor
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submitText(_:))
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = placeholder
        context.coordinator.focusIfNeeded()
    }
}

@MainActor
struct CommandBar: View {
    @ObservedObject var session: Session
    @ObservedObject var layout: CommandLayout
    let dismiss: () -> Void
    let resize: (CGSize) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var active: Bool { session.active }
    private var accent: Color { session.listening ? .teal : .accentColor }

    // First-run teaching: while the field is empty the placeholder rotates
    // through concrete commands the product actually performs, so a new user
    // learns the vocabulary without reading any documentation.
    private static let hints = [
        "What should I do?",
        "Say: scroll down",
        "Say: click Save",
        "Say: open Safari",
        "Say: type hello in the search field",
        "Say: page down",
        "Say: press return",
        "Say: go back"
    ]
    @State private var hintIndex = 0
    private var placeholder: String {
        session.text.isEmpty ? Self.hints[hintIndex % Self.hints.count] : "What should I do?"
    }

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
                    NativeCommandField(
                        text: Binding(get: { session.text }, set: { value in
                            // AppKit can echo a programmatic field update back to the binding.
                            if value != session.text { session.edit(value) }
                        }),
                        placeholder: placeholder,
                        focusRequest: layout.focusRequest,
                        submit: session.submit
                    )
                    .frame(height: 21)
                    .accessibilityLabel("Command")
                    .onAppear {
                        Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
                            Task { @MainActor in
                                guard session.text.isEmpty, !session.active else { return }
                                hintIndex += 1
                            }
                        }
                    }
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
