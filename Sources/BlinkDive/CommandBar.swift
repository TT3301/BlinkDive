import SwiftUI

final class CommandLayout: ObservableObject {
    @Published var focusRequest = 0
}

private enum BarTheme {
    static let liveEmerald = Color(red: 62 / 255, green: 207 / 255, blue: 142 / 255) // #3ECF8E surgical live indicator only

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 20 / 255, green: 20 / 255, blue: 20 / 255).opacity(0.96)
            : Color.white.opacity(0.97)
    }

    static func border(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11)
    }

    static func divider(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08)
    }

    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255)
    }

    static func muted(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 163 / 255, green: 163 / 255, blue: 163 / 255)
            : Color(red: 92 / 255, green: 92 / 255, blue: 92 / 255)
    }

    static func primaryBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255)
    }

    static func primaryFg(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 10 / 255, green: 10 / 255, blue: 10 / 255) : .white
    }

    static func secondaryBg(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 36 / 255, green: 36 / 255, blue: 36 / 255)
            : Color(red: 244 / 255, green: 244 / 255, blue: 245 / 255)
    }

    static func secondaryBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.11)
    }
}

/// BlinkDive's own diving bird glyph loaded from the bundled high-res transparent PNG.
private struct BlinkDiveBirdGlyph: View {
    let size: CGFloat

    private static let image: NSImage? = {
        if let url = Bundle.main.url(forResource: "BirdMark", withExtension: "png"),
           let loaded = NSImage(contentsOf: url) {
            return loaded
        }
        return NSImage(named: "BlinkDiveTemplate")
    }()

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        }
    }
}

private struct AudioLevelBars: View {
    let color: Color
    let active: Bool
    let reduceMotion: Bool
    private let delays: [Double] = [0.0, 0.12, 0.24, 0.08]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !active || reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2.6) {
                ForEach(0..<delays.count, id: \.self) { i in
                    let wave = active && !reduceMotion
                        ? (0.5 + 0.5 * sin((t + delays[i]) * (2 * .pi / 0.85)))
                        : 0.25
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(color)
                        .frame(width: 2.6, height: 4.5 + 10.5 * wave)
                }
            }
            .frame(height: 15)
        }
        .accessibilityHidden(true)
    }
}

private struct NativeCommandField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let isDark: Bool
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
        field.font = .systemFont(ofSize: 14.5, weight: .regular)
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.submitText(_:))
        context.coordinator.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.textColor = isDark
            ? NSColor.white
            : NSColor(srgbRed: 17 / 255, green: 17 / 255, blue: 17 / 255, alpha: 1)
        let placeholderColor = isDark
            ? NSColor(srgbRed: 122 / 255, green: 122 / 255, blue: 122 / 255, alpha: 1)
            : NSColor(srgbRed: 138 / 255, green: 138 / 255, blue: 138 / 255, alpha: 1)
        let placeholderAttrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: placeholderColor,
            .font: NSFont.systemFont(ofSize: 14.5, weight: .regular)
        ]
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: placeholderAttrs)
        context.coordinator.focusIfNeeded()
    }
}

@MainActor
struct CommandBar: View {
    @ObservedObject var session: Session
    @ObservedObject var layout: CommandLayout
    let dismiss: () -> Void
    let resize: (CGSize) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var active: Bool { session.active }
    private var barWidth: CGFloat { 516 }

    private static let hints = [
        "Ask BlinkDive or type a command…",
        "Try: Open Settings",
        "Try: Open Chrome",
        "Try: 打開設置 或 打開 Chrome",
        "Try: Scroll down"
    ]
    @State private var hintIndex = 0
    @State private var appeared = false

    private var placeholder: String {
        session.listening ? "Listening — speak or type" : Self.hints[hintIndex % Self.hints.count]
    }

    private var stopButton: some View {
        Button { session.stop() } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(BarTheme.primaryBg(colorScheme))
                    .frame(width: 30, height: 30)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(BarTheme.primaryFg(colorScheme))
                    .frame(width: 9, height: 9)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop")
        .help("Stop (Esc)")
    }

    private var capsuleStopButton: some View {
        Button { session.stop() } label: {
            ZStack {
                Circle()
                    .fill(Color(red: 36 / 255, green: 36 / 255, blue: 36 / 255))
                    .frame(width: 24, height: 24)
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Stop")
        .help("Stop (Esc)")
    }

    private var microphone: some View {
        Button(action: session.toggleVoice) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(session.listening
                          ? BarTheme.primaryBg(colorScheme)
                          : BarTheme.secondaryBg(colorScheme))
                    .frame(width: 30, height: 30)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(session.listening ? Color.clear : BarTheme.secondaryBorder(colorScheme), lineWidth: 1)
                    )
                Image(systemName: session.listening ? "waveform" : "mic.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(session.listening ? BarTheme.primaryFg(colorScheme) : BarTheme.ink(colorScheme))
            }
        }
        .buttonStyle(.plain)
        .keyboardShortcut("d", modifiers: .command)
        .help(session.listening ? "Finish speaking" : "Speak a command (⌘D)")
        .accessibilityLabel(session.listening ? "Finish speaking" : "Speak a command")
    }

    var body: some View {
        VStack(spacing: 8) {
            if session.tracking {
                // Single crisp obsidian status capsule (matches Windows LiveStatus)
                HStack(spacing: 9) {
                    BlinkDiveBirdGlyph(size: 18)
                    if session.listening {
                        AudioLevelBars(color: BarTheme.liveEmerald, active: true, reduceMotion: reduceMotion)
                    } else {
                        Circle()
                            .fill(BarTheme.liveEmerald)
                            .frame(width: 7, height: 7)
                    }
                    Text(session.status.isEmpty ? "Listening…" : session.status)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                        .lineLimit(1)
                    Button { session.edit("") } label: {
                        Image(systemName: "pencil")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color(red: 163 / 255, green: 163 / 255, blue: 163 / 255))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("e", modifiers: .command)
                    .help("Stop and change command (⌘E)")
                    capsuleStopButton
                }
                .padding(.leading, 12)
                .padding(.trailing, 6)
                .padding(.vertical, 6)
                .background(Color(red: 16 / 255, green: 16 / 255, blue: 16 / 255).opacity(0.95), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.36), radius: 18, y: 7)
                .transition(reduceMotion ? .identity : .scale(scale: 0.92).combined(with: .opacity))
            } else {
                // Architectural monochrome command palette (matches Windows Bar)
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        if let icon = NSApp.applicationIconImage {
                            Image(nsImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 26, height: 26)
                        } else {
                            BlinkDiveBirdGlyph(size: 20)
                        }

                        NativeCommandField(
                            text: Binding(get: { session.text }, set: { value in
                                if value != session.text { session.edit(value) }
                            }),
                            placeholder: placeholder,
                            isDark: colorScheme == .dark,
                            focusRequest: layout.focusRequest,
                            submit: session.submit
                        )
                        .frame(height: 22)
                        .accessibilityLabel("Command")
                        .task {
                            while !Task.isCancelled {
                                try? await Task.sleep(for: .seconds(4))
                                guard !Task.isCancelled else { return }
                                guard session.text.isEmpty, !session.active else { continue }
                                hintIndex += 1
                            }
                        }

                        if session.listening || session.speaking {
                            AudioLevelBars(color: BarTheme.liveEmerald, active: true, reduceMotion: reduceMotion)
                        } else if session.busy {
                            ProgressView()
                                .controlSize(.small)
                        }

                        if !active && session.text.isEmpty {
                            Button(action: dismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(BarTheme.muted(colorScheme))
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Hide")
                            .help("Hide (Esc)")
                        }

                        microphone

                        if active {
                            stopButton
                        } else if !session.text.isEmpty {
                            Button(action: session.submit) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(BarTheme.primaryFg(colorScheme))
                                    .frame(width: 30, height: 30)
                                    .background(BarTheme.primaryBg(colorScheme),
                                                in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Submit command")
                            .help("Submit command (Return)")
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 10)
                    .frame(height: 50)

                    if session.proposal != nil || !session.status.isEmpty {
                        Rectangle()
                            .fill(BarTheme.divider(colorScheme))
                            .frame(height: 1)

                        HStack(spacing: 12) {
                            Text(session.proposal ?? (!session.heard.isEmpty ? "Heard: \(session.heard)" :
                                                        !session.replyCaption.isEmpty ? session.replyCaption : session.status))
                                .font(.system(size: 13, weight: session.proposal == nil ? .regular : .medium))
                                .foregroundStyle(session.proposal == nil ? BarTheme.muted(colorScheme) : BarTheme.ink(colorScheme))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if session.proposal != nil {
                                let revision = session.proposalRevision
                                Button {
                                    session.confirm(revision: revision)
                                } label: {
                                    Text("Confirm")
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(BarTheme.primaryFg(colorScheme))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 6)
                                        .background(BarTheme.primaryBg(colorScheme),
                                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .id(revision)
                                .keyboardShortcut(.return, modifiers: .command)
                                .help("Confirm (⌘Return)")
                            } else if session.showConnectModelAction {
                                Button {
                                    session.openModelsSettings?()
                                } label: {
                                    Text("Connect AI model")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(BarTheme.primaryFg(colorScheme))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(BarTheme.primaryBg(colorScheme),
                                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .help("Open Settings → Models (⌘,)")
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                    }
                }
                .frame(width: barWidth)
                .background(BarTheme.surface(colorScheme),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(BarTheme.border(colorScheme), lineWidth: 1))
                .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 22, y: 9)
                .transition(reduceMotion ? .identity : .scale(scale: 0.96, anchor: .top).combined(with: .opacity))
            }
        }
        .fixedSize()
        .padding(.horizontal, 26)
        .padding(.top, 16)
        .padding(.bottom, 28)
        .offset(y: appeared || reduceMotion ? 0 : -8)
        .opacity(appeared || reduceMotion ? 1 : 0)
        .onAppear {
            if reduceMotion { appeared = true }
            else {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    appeared = true
                }
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: session.tracking)
        .animation(reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.86), value: session.proposal != nil)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: active)
        .background(GeometryReader { proxy in
            Color.clear.onChange(of: proxy.size, initial: true) { _, size in
                DispatchQueue.main.async { resize(size) }
            }
        })
    }
}
