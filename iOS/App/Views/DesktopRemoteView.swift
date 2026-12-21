import BlinkDiveMobileCore
import SwiftUI

/// Yosei-inspired Remote Computer Mode for Windows with iOS 26/27 Liquid Glass UI.
/// Displays the live Windows desktop over pinned LAN TLS, supports direct tap/double-tap/
/// right-click/scroll, and lets you speak directly on iPhone to execute commands on Windows.
struct DesktopRemoteView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var fillScreen = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var rightClickMode = false
    @State private var trackpadScrollMode = false
    @State private var showQuickInput = false
    @State private var showCommandSheet = false
    @State private var touchRipple: TouchRipple?

    private struct TouchRipple: Identifiable, Equatable {
        let id = UUID()
        let point: CGPoint
        let accent: Color
    }

    var body: some View {
        ZStack {
            if appState.isPaired {
                liveRemoteWorkspace
            } else {
                unpairedOnboardingStage
            }
        }
        .onAppear {
            if appState.isPaired && appState.appMode == .remoteComputer {
                appState.startRemoteScreenStream()
            }
        }
        .onDisappear {
            appState.stopRemoteScreenStream()
        }
        .onChange(of: appState.isPaired) { _, paired in
            if paired && appState.appMode == .remoteComputer {
                appState.startRemoteScreenStream()
            } else {
                appState.stopRemoteScreenStream()
            }
        }
        .onChange(of: scene) { _, phase in
            if phase == .active && appState.isPaired && appState.appMode == .remoteComputer {
                appState.startRemoteScreenStream()
            } else if phase != .active {
                appState.stopRemoteScreenStream()
            }
        }
        .sheet(isPresented: $showCommandSheet) {
            RemoteCommandSheet()
                .environmentObject(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Unpaired Liquid Glass Pairing Stage

    private var unpairedOnboardingStage: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Luminous glass pairing emblem
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        Color(red: 0.24, green: 0.81, blue: 0.56).opacity(0.28),
                                        Color.cyan.opacity(0.12),
                                        .clear
                                    ],
                                    center: .center,
                                    startRadius: 16,
                                    endRadius: 96
                                )
                            )
                            .frame(width: 192, height: 192)

                        HStack(spacing: 16) {
                            Image(systemName: "iphone.gen3")
                                .font(.system(size: 32, weight: .light))
                            Image(systemName: "wave.3.right")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(Color(red: 0.24, green: 0.81, blue: 0.56))
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 38, weight: .light))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 28)
                        .frame(height: 92)
                        .blinkGlass(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    }
                    .padding(.top, 12)

                    VStack(spacing: 10) {
                        Text("Remote Windows PC")
                            .font(.largeTitle.bold())
                            .tracking(-0.8)
                        Text("Mirror your Windows screen live over local Wi-Fi, tap or scroll directly, and speak commands straight from iPhone.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                    }

                    // Single-PC security badge
                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundStyle(Color(red: 0.24, green: 0.81, blue: 0.56))
                        Text("1 paired Windows PC at a time · Pinned TLS LAN")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .blinkGlass(Capsule())

                    // Primary pairing CTA
                    VStack(spacing: 12) {
                        Button {
                            appState.showQRScanner = true
                        } label: {
                            Label("Scan Windows QR Code", systemImage: "qrcode.viewfinder")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .frame(height: 54)
                                .background(Color(.label), in: Capsule())
                                .foregroundStyle(Color(.systemBackground))
                        }
                        .buttonStyle(.plain)

                        if appState.offline, let payload = appState.pairedPayload {
                            Button {
                                Task { await appState.refreshConnection() }
                            } label: {
                                Label(
                                    appState.checking ? "Reconnecting to \(payload.host)…" : "Reconnect to \(payload.host)",
                                    systemImage: "arrow.clockwise"
                                )
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .blinkGlass(Capsule(), interactive: true)
                            }
                            .buttonStyle(.plain)
                            .disabled(appState.checking)
                        }
                    }
                    .padding(.horizontal, 8)

                    if let banner = appState.pairingStatusBanner {
                        Text(banner)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)
                    }

                    // 3-step Liquid Glass setup card
                    VStack(alignment: .leading, spacing: 14) {
                        Text("HOW TO PAIR")
                            .font(.caption2.weight(.bold))
                            .tracking(1.4)
                            .foregroundStyle(.secondary)

                        pairingStepRow(
                            number: "1",
                            title: "Open BlinkDive on Windows",
                            detail: "Go to Settings → Connections → Pair iPhone on the same Wi-Fi."
                        )
                        Divider().opacity(0.4)
                        pairingStepRow(
                            number: "2",
                            title: "Scan the QR code",
                            detail: "Verifies the PC’s TLS SHA-256 fingerprint directly over LAN. Re-pairing replaces the previous PC."
                        )
                        Divider().opacity(0.4)
                        pairingStepRow(
                            number: "3",
                            title: "View, tap & speak live",
                            detail: "Tap anywhere on your Windows desktop or press the mic orb to speak commands."
                        )
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .blinkGlass(RoundedRectangle(cornerRadius: 24, style: .continuous))

                    Button {
                        withAnimation(.smooth(duration: 0.28)) {
                            appState.switchAppMode(.standalonePhone)
                        }
                    } label: {
                        Label("Switch to Standalone iPhone Mode", systemImage: "iphone.gen3")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 24)
                }
                .padding(.horizontal, 20)
            }
            .navigationTitle("Remote PC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ModeAccountPill()
                }
                ToolbarItem(placement: .topBarTrailing) {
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

    private func pairingStepRow(number: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number)
                .font(.caption.weight(.bold).monospacedDigit())
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.10), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Paired Live Windows Desktop Stage

    private var liveRemoteWorkspace: some View {
        ZStack {
            // Pure obsidian backdrop behind the mirrored Windows screen
            Color(red: 0.02, green: 0.024, blue: 0.032)
                .ignoresSafeArea()

            // Live mirrored Windows screen with exact Direct Touch coordinate mapping
            GeometryReader { proxy in
                let canvasSize = proxy.size
                let frameSize = appState.remoteScreenSize
                let renderedRect = Self.aspectRect(
                    contentSize: frameSize,
                    in: canvasSize,
                    fill: fillScreen
                )

                ZStack {
                    if let data = appState.remoteScreenImageData, let image = UIImage(data: data) {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: fillScreen ? .fill : .fit)
                            .frame(width: canvasSize.width, height: canvasSize.height)
                            .scaleEffect(zoomScale)
                            .clipped()
                            .contentShape(Rectangle())
                            .simultaneousGesture(
                                MagnifyGesture()
                                    .onChanged { value in
                                        zoomScale = min(3.0, max(1.0, lastZoomScale * value.magnification))
                                    }
                                    .onEnded { _ in
                                        lastZoomScale = zoomScale
                                    }
                            )
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 28)
                                    .onEnded { value in
                                        guard trackpadScrollMode else { return }
                                        let dy = value.translation.height
                                        guard abs(dy) > 28 else { return }
                                        let wheel = Int(max(-1200, min(1200, dy * 3.5)))
                                        Task { await appState.sendRemoteTouch(action: .scroll, nx: 0.5, ny: 0.5, deltaY: wheel) }
                                    }
                            )
                            .onTapGesture(count: 2) { location in
                                dispatchCanvasTouch(
                                    at: location,
                                    renderedRect: renderedRect,
                                    canvasSize: canvasSize,
                                    action: .doubleClick
                                )
                            }
                            .onTapGesture(count: 1) { location in
                                dispatchCanvasTouch(
                                    at: location,
                                    renderedRect: renderedRect,
                                    canvasSize: canvasSize,
                                    action: rightClickMode ? .rightClick : .click
                                )
                            }
                            .onLongPressGesture(minimumDuration: 0.45) {
                                // Long-press toggles right-click mode with haptic feedback
                                rightClickMode.toggle()
                            }
                    } else {
                        VStack(spacing: 14) {
                            ProgressView()
                                .tint(.white)
                                .controlSize(.large)
                            Text("Connecting live Windows desktop…")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white.opacity(0.85))
                            if let host = appState.pairedPayload?.displayAddress {
                                Text(host)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.white.opacity(0.5))
                            }
                        }
                    }

                    // Animated Liquid Glass tap ripple
                    if let ripple = touchRipple {
                        TouchRippleRing(color: ripple.accent)
                            .position(ripple.point)
                            .id(ripple.id)
                            .allowsHitTesting(false)
                    }
                }
            }
            .ignoresSafeArea(edges: .horizontal)

            // Floating Top Liquid Glass Status Bar + Bottom Control Dock
            VStack(spacing: 0) {
                topGlassBar
                    .padding(.horizontal, 14)
                    .padding(.top, 6)

                Spacer()

                // Floating Voice HUD / Touch Feedback above control dock
                VStack(spacing: 8) {
                    if appState.isListeningForPC {
                        ObsidianVoiceCapsule(
                            statusText: appState.speechController.preparation ?? "Speak to Windows…",
                            audioLevel: appState.speechController.normalizedAudioLevel,
                            isListening: true
                        ) {
                            appState.stopAllVoiceAndActions()
                        }
                        .frame(maxWidth: 276)

                        if !appState.voiceEngine.liveTranscript.isEmpty {
                            Text(appState.voiceEngine.liveTranscript)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .frame(maxWidth: 320)
                                .background(Color(red: 0.04, green: 0.045, blue: 0.06).opacity(0.94), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8)
                                )
                        }
                    } else if let feedback = appState.remoteTouchFeedback {
                        Text(feedback)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color(red: 0.05, green: 0.06, blue: 0.08).opacity(0.88), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.8))
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
                .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: appState.isListeningForPC)
                .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: appState.remoteTouchFeedback)
                .padding(.bottom, 10)

                if showQuickInput {
                    HStack(spacing: 8) {
                        TextField("Send command to Windows…", text: $appState.desktopCommandText)
                            .textFieldStyle(.plain)
                            .foregroundStyle(.white)
                            .submitLabel(.send)
                            .onSubmit {
                                Task {
                                    _ = await appState.sendDesktopCommand()
                                    _ = await appState.refreshRemoteScreenOnce()
                                }
                            }
                        Button {
                            Task {
                                _ = await appState.sendDesktopCommand()
                                _ = await appState.refreshRemoteScreenOnce()
                            }
                        } label: {
                            Image(systemName: "arrow.up.circle.fill")
                                .font(.title2)
                                .foregroundStyle(Color(red: 0.24, green: 0.81, blue: 0.56))
                        }
                        .buttonStyle(.plain)
                        .disabled(appState.desktopCommandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .blinkGlass(Capsule(), interactive: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                bottomGlassDock
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var topGlassBar: some View {
        HStack(spacing: 8) {
            // Live Windows host & active window capsule
            HStack(spacing: 8) {
                Circle()
                    .fill(Color(red: 0.24, green: 0.81, blue: 0.56))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(appState.remoteMachineName.isEmpty ? (appState.pairedPayload?.host ?? "Windows PC") : appState.remoteMachineName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !appState.remoteWindowTitle.isEmpty {
                        Text(appState.remoteWindowTitle)
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                }
                if let ms = appState.remoteLatencyMs {
                    Text("\(ms)ms")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(Color(red: 0.24, green: 0.81, blue: 0.56))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 40)
            .blinkGlass(Capsule())

            Spacer(minLength: 4)

            ModeAccountPill(compact: true)

            Button {
                withAnimation(.smooth(duration: 0.2)) {
                    fillScreen.toggle()
                    zoomScale = 1.0
                    lastZoomScale = 1.0
                }
            } label: {
                Image(systemName: fillScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .blinkGlass(Circle(), interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(fillScreen ? "Fit desktop" : "Fill screen")

            Menu {
                Button {
                    Task { _ = await appState.refreshRemoteScreenOnce() }
                } label: {
                    Label("Refresh screen", systemImage: "arrow.clockwise")
                }
                Button {
                    appState.showQRScanner = true
                } label: {
                    Label("Pair another Windows PC", systemImage: "qrcode.viewfinder")
                }
                Button {
                    appState.showSettings = true
                } label: {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                Divider()
                Button(role: .destructive) {
                    appState.disconnectPC()
                } label: {
                    Label("Disconnect PC", systemImage: "xmark.circle")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .blinkGlass(Circle(), interactive: true)
            }
            .accessibilityLabel("PC options")
        }
    }

    private var bottomGlassDock: some View {
        HStack(spacing: 10) {
            // Left control cluster: Touch / Trackpad Scroll + Right-click
            HStack(spacing: 4) {
                dockToolButton(
                    icon: trackpadScrollMode ? "hand.draw" : (rightClickMode ? "cursorarrow.click.2" : "hand.tap"),
                    label: trackpadScrollMode ? "Trackpad scroll" : (rightClickMode ? "Right-click" : "Direct touch"),
                    active: trackpadScrollMode || rightClickMode
                ) {
                    if !rightClickMode && !trackpadScrollMode {
                        trackpadScrollMode = true
                    } else if trackpadScrollMode {
                        trackpadScrollMode = false
                        rightClickMode = true
                    } else {
                        rightClickMode = false
                    }
                }

                dockToolButton(icon: "chevron.up", label: "Scroll up", active: false) {
                    Task { await appState.sendRemoteTouch(action: .scroll, nx: 0.5, ny: 0.5, deltaY: 420) }
                }

                dockToolButton(icon: "chevron.down", label: "Scroll down", active: false) {
                    Task { await appState.sendRemoteTouch(action: .scroll, nx: 0.5, ny: 0.5, deltaY: -420) }
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 54)
            .blinkGlass(Capsule(), interactive: true)

            Spacer(minLength: 4)

            // Center hero: Speak directly on iPhone → Execute on Windows
            Button {
                appState.toggleRemoteVoiceForPC()
            } label: {
                ZStack {
                    Circle()
                        .fill(
                            appState.isListeningForPC
                                ? Color(red: 0.24, green: 0.81, blue: 0.56)
                                : Color.white
                        )
                        .frame(width: 60, height: 60)
                        .shadow(
                            color: (appState.isListeningForPC ? Color(red: 0.24, green: 0.81, blue: 0.56) : .white).opacity(0.42),
                            radius: 14,
                            y: 4
                        )
                    Image(systemName: appState.isListeningForPC ? "waveform" : "mic.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.black)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(appState.isListeningForPC ? "Finish speaking to PC" : "Speak to Windows PC")

            Spacer(minLength: 4)

            // Right control cluster: Quick Type Bar + Commands History + Settings
            HStack(spacing: 4) {
                dockToolButton(icon: "keyboard", label: "Quick command input", active: showQuickInput) {
                    withAnimation(.smooth(duration: 0.2)) { showQuickInput.toggle() }
                }
                dockToolButton(icon: "list.bullet.rectangle", label: "Command history", active: !appState.desktopHistory.isEmpty) {
                    showCommandSheet = true
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 54)
            .blinkGlass(Capsule(), interactive: true)
        }
    }

    private func dockToolButton(icon: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(active ? Color(red: 0.24, green: 0.81, blue: 0.56) : .white)
                .frame(width: 42, height: 42)
                .background(active ? Color.white.opacity(0.14) : Color.clear, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - Coordinate Mapping (Exact Aspect-Ratio Aware Touch)

    private func dispatchCanvasTouch(
        at location: CGPoint,
        renderedRect: CGRect,
        canvasSize: CGSize,
        action: DesktopTouchAction
    ) {
        // Undo centered zoom scale around canvas center before normalizing
        let cx = canvasSize.width / 2
        let cy = canvasSize.height / 2
        let unzoomed = CGPoint(
            x: cx + (location.x - cx) / max(zoomScale, 0.01),
            y: cy + (location.y - cy) / max(zoomScale, 0.01)
        )
        guard renderedRect.width > 1, renderedRect.height > 1 else { return }
        let nx = Double((unzoomed.x - renderedRect.minX) / renderedRect.width)
        let ny = Double((unzoomed.y - renderedRect.minY) / renderedRect.height)
        guard (0.0...1.0).contains(nx), (0.0...1.0).contains(ny) else { return }

        touchRipple = TouchRipple(
            point: location,
            accent: action == .rightClick ? .orange : Color(red: 0.24, green: 0.81, blue: 0.56)
        )
        Task {
            await appState.sendRemoteTouch(action: action, nx: nx, ny: ny)
        }
    }

    private static func aspectRect(contentSize: CGSize, in bounds: CGSize, fill: Bool) -> CGRect {
        guard contentSize.width > 0, contentSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return CGRect(origin: .zero, size: bounds)
        }
        let sx = bounds.width / contentSize.width
        let sy = bounds.height / contentSize.height
        let scale = fill ? max(sx, sy) : min(sx, sy)
        let w = contentSize.width * scale
        let h = contentSize.height * scale
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }
}

private struct TouchRippleRing: View {
    let color: Color
    @State private var expand = false

    var body: some View {
        Circle()
            .stroke(color, lineWidth: 2.2)
            .frame(width: expand ? 46 : 12, height: expand ? 46 : 12)
            .opacity(expand ? 0 : 0.95)
            .onAppear {
                withAnimation(.easeOut(duration: 0.42)) {
                    expand = true
                }
            }
    }
}

// MARK: - Keyboard Commands, Quick Actions & History Sheet

private struct RemoteCommandSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private var commandUTF16Count: Int {
        PairingDesktopRequest.normalizeCommand(appState.desktopCommandText).utf16.count
    }

    private var isOverLimit: Bool {
        commandUTF16Count > PairingPayload.maxDesktopCommandUTF16
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("e.g. Open Chrome and search weather", text: $appState.desktopCommandText, axis: .vertical)
                        .lineLimit(2...4)

                    HStack {
                        Text("\(commandUTF16Count) / \(PairingPayload.maxDesktopCommandUTF16)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(isOverLimit ? .red : .secondary)
                        Spacer()
                        Button {
                            Task {
                                _ = await appState.sendDesktopCommand()
                                _ = await appState.refreshRemoteScreenOnce()
                            }
                        } label: {
                            if appState.isSendingDesktopCommand {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Run on PC").fontWeight(.semibold)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(appState.isSendingDesktopCommand || commandUTF16Count == 0 || isOverLimit)
                    }
                } header: {
                    Text("Send Command to Windows")
                } footer: {
                    Text("Runs immediately when confirmation is turned off in BlinkDive on Windows, or prompts for review otherwise.")
                }

                Section("Quick Actions") {
                    ForEach(["Open Chrome", "Find Settings", "Scroll down", "Scroll up", "Click Save"], id: \.self) { sample in
                        Button {
                            Task {
                                _ = await appState.sendDesktopCommand(sample)
                                _ = await appState.refreshRemoteScreenOnce()
                            }
                        } label: {
                            HStack {
                                Text(sample).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "paperplane").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .disabled(appState.isSendingDesktopCommand)
                    }
                }

                if !appState.desktopHistory.isEmpty {
                    Section("Recent Commands") {
                        ForEach(appState.desktopHistory) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    statusIcon(entry.status)
                                    Text(entry.command).font(.subheadline.weight(.medium))
                                    Spacer()
                                    if entry.canRefresh && appState.isPaired {
                                        Button {
                                            Task { await appState.refreshDesktopCommand(entry.id) }
                                        } label: {
                                            Image(systemName: "arrow.clockwise").frame(width: 36, height: 36)
                                        }
                                        .buttonStyle(.borderless)
                                        .disabled(entry.checking)
                                    }
                                }
                                Text(entry.response)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("Windows Commands")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func statusIcon(_ status: DesktopCommandStatus) -> some View {
        switch status {
        case .pending: Image(systemName: "paperplane").foregroundStyle(.secondary)
        case .running: Image(systemName: "clock").foregroundStyle(.blue)
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .cancelled: Image(systemName: "xmark.circle").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }
}
