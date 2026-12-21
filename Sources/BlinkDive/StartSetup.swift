import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import DiveCore
import SwiftUI

/// First-launch guide: one step at a time, one primary action, skippable.
@MainActor
final class StartSetupController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let onFinished: () -> Void

    init(onFinished: @escaping () -> Void) {
        self.onFinished = onFinished
    }

    func show() {
        if let window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let root = StartSetupView(finish: { [weak self] in self?.finish() })
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        let size = NSSize(width: 640, height: 560)
        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "BlinkDive"
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.contentView = hosting
        win.isReleasedWhenClosed = false
        win.isOpaque = true
        win.backgroundColor = .windowBackgroundColor
        win.delegate = self
        win.center()
        window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        finish()
    }

    private func finish() {
        AppPreferencesStore().sawStartSetup = true
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        onFinished()
    }
}

private struct StartSetupView: View {
    let finish: () -> Void
    @State private var step = 0
    @State private var accessibility = Desktop.isAccessibilityTrusted()
    @State private var screen = Desktop.isScreenRecordingTrusted()
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @Environment(\.colorScheme) private var colorScheme

    private let lastStep = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                setupBird
                VStack(alignment: .leading, spacing: 4) {
                    Text("BLINKDIVE")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.6)
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(.system(size: 26, weight: .semibold))
                }
                Spacer()
                Text("\(step + 1) / \(lastStep + 1)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 10)

            progress
                .padding(.bottom, 22)

            Text(subtitle)
                .font(.system(size: 14.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 22)

            stepBody

            Spacer(minLength: 18)

            HStack {
                Button("Skip for now", action: finish)
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if step > 0 {
                    Button("Back") { step -= 1 }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .medium))
                        .padding(.trailing, 8)
                }
                Button(action: advance) {
                    Text(step == lastStep ? "Start using BlinkDive" : "Continue")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(colorScheme == .dark ? Color.white : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 36)
        .padding(.top, 40)
        .padding(.bottom, 28)
        .frame(width: 640, height: 560, alignment: .topLeading)
        .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
        .background(colorScheme == .dark
                    ? Color(red: 22 / 255, green: 22 / 255, blue: 24 / 255)
                    : Color.white)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onReceive(Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()) { _ in
            refresh()
        }
    }

    private var title: String {
        switch step {
        case 0: return "Speak, and the Mac follows"
        case 1: return "Allow the Mac permissions"
        case 2: return "Try one command"
        case 3: return "Optional: connect a model"
        default: return "You are ready"
        }
    }

    private var subtitle: String {
        switch step {
        case 0:
            return "BlinkDive turns a sentence into a desktop action. You can type or talk. Local commands stay on this Mac unless Apple Speech needs the network for a language, or you later connect a model."
        case 1:
            return "Grant each permission when you are ready. Typing still works if you skip the microphone."
        case 2:
            return "Open the bar, then try a small command. Watch the highlight before anything runs."
        case 3:
            return "Local commands work offline. Connect ChatGPT or InstaBox later from Settings if you want multi-step help."
        default:
            return "Press Control-Option-Space any time. Escape stops the current action."
        }
    }

    @ViewBuilder private var stepBody: some View {
        switch step {
        case 0:
            setupCard {
                labeled("1", "Open the bar with Control-Option-Space")
                labeled("2", "Say or type what you want")
                labeled("3", "BlinkDive can start the first step while you are still speaking")
            }
        case 1:
            setupCard {
                permissionRow("Accessibility", detail: "Lets BlinkDive click and type.", granted: accessibility) {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    openPrivacy("Privacy_Accessibility")
                }
                permissionRow("Screen Recording", detail: "Lets BlinkDive read the front window.", granted: screen) {
                    _ = CGRequestScreenCaptureAccess()
                    openPrivacy("Privacy_ScreenCapture")
                }
                permissionRow("Microphone", detail: "Used only when you speak.", granted: microphone) {
                    Task { microphone = await AVCaptureDevice.requestAccess(for: .audio) }
                }
            }
        case 2:
            setupCard {
                labeled("⌘", "Press Control-Option-Space")
                labeled("Aa", "Type Find Settings, then Return")
                labeled("✓", "Confirm only if a preview asks you to")
            }
        case 3:
            setupCard {
                labeled("ChatGPT", "Sign in from Settings → Models. Tokens stay in the Keychain.")
                labeled("InstaBox", "Authorize the CLI or an API key. BlinkDive can then deploy the GPU model without the console.")
                labeled("Privacy", "Codex credentials are never uploaded to BlinkDive.")
            }
        default:
            setupCard {
                labeled("⌃⌥Space", "Show or hide the command bar")
                labeled("⌘D", "Start or stop voice")
                labeled("Esc", "Stop immediately")
            }
        }
    }

    private var progress: some View {
        HStack(spacing: 8) {
            ForEach(0...lastStep, id: \.self) { index in
                Capsule()
                    .fill(index <= step ? Color.primary : Color.primary.opacity(0.12))
                    .frame(height: 4)
            }
        }
    }

    private var setupBird: some View {
        Group {
            if let url = Bundle.main.url(forResource: "BirdMark", withExtension: "png"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 22, height: 22)
            }
        }
        .frame(width: 40, height: 40)
        .background(Color(red: 16 / 255, green: 16 / 255, blue: 16 / 255),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func setupCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            content()
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(colorScheme == .dark ? Color(red: 36 / 255, green: 36 / 255, blue: 40 / 255) : Color(red: 247 / 255, green: 247 / 255, blue: 248 / 255))
        )
    }

    private func labeled(_ mark: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(mark)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 64, alignment: .leading)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 14))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func permissionRow(_ title: String, detail: String, granted: Bool, allow: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14.5, weight: .medium))
                Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer()
            Text(granted ? "Ready" : "Needed")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            if !granted {
                Button("Allow", action: allow)
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private func advance() {
        if step >= lastStep { finish() }
        else { step += 1 }
    }

    private func refresh() {
        accessibility = Desktop.isAccessibilityTrusted()
        screen = Desktop.isScreenRecordingTrusted()
        microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
