import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import DiveCore
import SwiftUI

/// First-launch setup: permissions, microphone, and how to begin.
/// Matches Settings: quiet surfaces, careful type, BlinkDive branding only.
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
        let size = NSSize(width: 520, height: 608)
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
    @State private var accessibility = Desktop.isAccessibilityTrusted()
    @State private var screen = Desktop.isScreenRecordingTrusted()
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                setupBird
                VStack(alignment: .leading, spacing: 3) {
                    Text("BLINKDIVE")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(1.6)
                        .foregroundStyle(.secondary)
                    Text("Set up this Mac")
                        .font(.system(size: 22, weight: .semibold))
                        .tracking(-0.3)
                }
                Spacer()
            }
            .padding(.bottom, 10)

            Text("Allow access, then open the bar and speak or type.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.bottom, 18)

            setupCard(title: "Permissions") {
                Text("Accessibility lets BlinkDive click and type. Screen Recording lets it read the front window.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                permissionRow("Accessibility", granted: accessibility) {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    openPrivacy("Privacy_Accessibility")
                }
                permissionRow("Screen Recording", granted: screen) {
                    _ = CGRequestScreenCaptureAccess()
                    openPrivacy("Privacy_ScreenCapture")
                }
            }

            setupCard(title: "Microphone") {
                Text("Used only when you speak. Typing still works without it.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                permissionRow("Microphone", granted: microphone) {
                    Task { microphone = await AVCaptureDevice.requestAccess(for: .audio) }
                }
            }

            setupCard(title: "How to begin") {
                Text("Press Control-Option-Space to open BlinkDive. Speak, or type a command. Escape stops the current action.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 14)

            HStack {
                Button("Check again") { refresh() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: finish) {
                    Text("Start using BlinkDive")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(colorScheme == .dark ? Color.white : Color(red: 24 / 255, green: 24 / 255, blue: 27 / 255),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 36)
        .padding(.bottom, 24)
        .frame(width: 520, height: 608, alignment: .topLeading)
        .background(colorScheme == .dark
                    ? Color.black
                    : Color.white)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
        .onReceive(Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()) { _ in
            refresh()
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
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func setupCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(colorScheme == .dark ? Color(red: 10 / 255, green: 10 / 255, blue: 13 / 255) : Color(red: 247 / 255, green: 247 / 255, blue: 248 / 255))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(colorScheme == .dark ? Color(red: 31 / 255, green: 31 / 255, blue: 36 / 255) : Color(red: 228 / 255, green: 228 / 255, blue: 231 / 255),
                              lineWidth: 1)
        )
        .padding(.bottom, 10)
    }

    private func permissionRow(_ title: String, granted: Bool, allow: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
            Spacer()
            Text(granted ? "Ready" : "Needed")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            if !granted {
                Button("Allow", action: allow)
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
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
