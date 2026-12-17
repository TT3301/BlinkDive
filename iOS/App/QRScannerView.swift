@preconcurrency import AVFoundation
import BlinkDiveMobileCore
import SwiftUI

struct QRScannerSheet: View {
    @EnvironmentObject private var app: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Phase = .camera
    @State private var candidate: PairingPayload?
    @State private var connection: Task<Void, Never>?

    private enum Phase: Equatable {
        case camera, unavailable, review, connecting, connected, failed(String)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Group {
                        switch phase {
                        case .camera:
                            CameraQRView(onCode: { code in
                                if phase == .camera { scan(code) }
                            }) {
                                if phase == .camera { phase = .unavailable }
                            }
                                .background(.black)
                                .clipShape(RoundedRectangle(cornerRadius: 30))
                                .overlay {
                                    Image(systemName: "viewfinder")
                                        .resizable()
                                        .fontWeight(.ultraLight)
                                        .foregroundStyle(.white)
                                        .padding(15)
                                        .accessibilityHidden(true)
                                }
                        case .review:
                            symbol("desktopcomputer", .accentColor)
                        case .connecting:
                            ProgressView().controlSize(.large)
                        case .connected:
                            symbol("checkmark.circle.fill", .green)
                        case .failed:
                            symbol("wifi.exclamationmark", .orange)
                        case .unavailable:
                            symbol("qrcode.viewfinder", .secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: phase == .camera ? 278 : 104)
                    .padding(.top, 24)
                    .accessibilityHidden(true)

                    VStack(spacing: 10) {
                        Text(LocalizedStringKey(title)).font(.title.bold())
                        Text(LocalizedStringKey(detail)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.center)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    .id(title)

                    if let candidate, phase != .connected {
                        VStack(spacing: 6) {
                            Text(candidate.displayAddress)
                                .font(.body.monospacedDigit().weight(.semibold))
                                .accessibilityIdentifier("pair.destination")
                            Text("SHA-256  " + candidate.shortFingerprint)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        .privacySensitive()
                    }
                    if phase == .connected {
                        Button("Done") { dismiss() }
                            .buttonStyle(.borderedProminent)
                    } else if phase == .review, let candidate {
                        if !app.voiceEngine.messages.isEmpty || app.voiceTaskActive {
                            Text("This ends the current Talk session and clears its messages.")
                                .font(.footnote).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        if app.pairedPayload != nil {
                            Text("Pairing replaces the current connection and clears its command history.")
                                .font(.footnote).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        Button("Pair Computer") { verify(candidate) }
                            .buttonStyle(.borderedProminent)
                            .disabled(app.isSendingDesktopCommand || scene != .active)
                            .accessibilityIdentifier("pair.confirm")
                        Button("Scan Again") { rescan() }
                    } else if phase != .connecting {
                        if phase == .unavailable {
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                        }
                        if case .failed = phase {
                            if let candidate {
                                Button("Try Again") { verify(candidate) }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(app.isSendingDesktopCommand)
                            }
                            Button("Scan Again") { rescan() }
                        }
                        PasteButton(payloadType: String.self) { values in
                            if let code = values.first { scan(code) }
                        }
                        .buttonBorderShape(.capsule)
                        .accessibilityLabel("Paste pairing code")
                    }
                }
                .controlSize(.large)
                .padding(.horizontal, 28)
            }
            .scrollBounceBehavior(.basedOnSize)
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: phase)
            .sensoryFeedback(.success, trigger: phase == .connected) { _, success in success }
            .toolbar {
                if phase != .connected {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            connection?.cancel()
                            dismiss()
                        }
                    }
                }
            }
            .onChange(of: scene) { _, new in
                if new == .active && phase == .unavailable && AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                    phase = .camera
                }
                if new == .background && phase == .connecting {
                    connection?.cancel()
                    phase = .review
                }
            }
            .onDisappear { connection?.cancel() }
        }
    }

    private func symbol(_ name: String, _ tint: Color) -> some View {
        Image(systemName: name).font(.system(size: 76, weight: .light)).foregroundStyle(tint)
    }

    private var title: String {
        switch phase {
        case .camera: return "Scan the code"
        case .unavailable: return "Camera unavailable"
        case .review: return "Check your computer"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .failed: return "Couldn’t connect"
        }
    }

    private var detail: String {
        switch phase {
        case .camera:
            return "On your PC, go to Settings → Connections → Pair iPhone. Keep both devices on the same Wi-Fi."
        case .unavailable:
            return "Allow camera access in Settings or paste a BlinkDive pairing code."
        case .review:
            return "Match the IP address with the one selected on your PC. Pairing makes this computer your assistant for new questions."
        case .connecting:
            return "Checking the connection to your PC."
        case .connected:
            return "Close Settings on your PC to receive commands. Review each request there."
        case .failed(let reason): return reason
        }
    }

    private func scan(_ code: String) {
        guard phase != .connecting, phase != .connected, phase != .review else { return }
        candidate = nil
        guard let payload = try? PairingPayload.parse(jsonString: code) else {
            phase = .failed("Use the code from Pair iPhone in BlinkDive Settings on your PC.")
            return
        }
        candidate = payload
        phase = .review
    }

    private func rescan() {
        candidate = nil
        phase = .camera
    }

    private func verify(_ payload: PairingPayload) {
        guard candidate == payload, phase != .connecting, phase != .connected,
              scene == .active, !app.isSendingDesktopCommand else { return }
        connection?.cancel()
        phase = .connecting
        connection = Task {
            do {
                try Task.checkCancellation()
                try await app.connect(payload)
                guard !Task.isCancelled else { return }
                candidate = nil
                phase = .connected
            } catch is CancellationError {
                if !Task.isCancelled { phase = .review }
            } catch let error as PairingError where error.shouldDisconnectSession {
                guard !Task.isCancelled else { return }
                candidate = nil
                phase = .failed("This code is no longer valid. Scan a fresh code on your PC.")
            } catch {
                if !Task.isCancelled {
                    phase = .failed("Check Local Network access in Settings and connect both devices to the same Wi-Fi.")
                }
            }
        }
    }
}

private struct CameraQRView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onUnavailable: () -> Void

    func makeUIViewController(context: Context) -> QRScannerViewController {
        let vc = QRScannerViewController()
        vc.onCode = onCode
        vc.onUnavailable = onUnavailable
        return vc
    }

    func updateUIViewController(_ uiViewController: QRScannerViewController, context: Context) {}
}

private final class QRScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onUnavailable: (() -> Void)?

    private let session = AVCaptureSession()
    // All configuration and start/stop calls share this serial queue.
    private let cameraQueue = DispatchQueue(label: "BlinkDive.Camera", qos: .userInitiated)
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var hasDeliveredCode = false
    private var visible = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        visible = true
        view.backgroundColor = .black
        if previewLayer != nil {
            cameraQueue.async { [session] in session.startRunning() }
            return
        }
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else {
                onUnavailable?()
                return
            }
            guard visible else { return }
            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.addSublayer(preview)
            previewLayer = preview

            let output = AVCaptureMetadataOutput()
            output.setMetadataObjectsDelegate(self, queue: .main)
            cameraQueue.async { [session, self] in
                guard Self.configure(session, output: output) else {
                    DispatchQueue.main.async {
                        if self.visible { self.onUnavailable?() }
                    }
                    return
                }
                session.startRunning()
            }
        }
    }

    nonisolated private static func configure(_ session: AVCaptureSession, output: AVCaptureMetadataOutput) -> Bool {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return false }
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        }
        session.addInput(input)
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        guard output.availableMetadataObjectTypes.contains(.qr) else { return false }
        output.metadataObjectTypes = [.qr]
        return true
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        visible = false
        cameraQueue.async { [session] in session.stopRunning() }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard visible, !hasDeliveredCode,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              obj.type == .qr,
              let value = obj.stringValue else { return }
        hasDeliveredCode = true
        cameraQueue.async { [session] in session.stopRunning() }
        onCode?(value)
    }
}
