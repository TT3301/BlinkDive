import AVFoundation
import SwiftUI

struct QRScannerSheet: View {
    let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var manualJSON: String = ""
    @State private var showManualEntry: Bool = false
    @State private var cameraUnavailable: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                if cameraUnavailable || showManualEntry {
                    manualEntryView
                } else {
                    cameraScannerView
                }
            }
            .navigationTitle("Pair with Computer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(showManualEntry ? "Camera" : "Paste JSON") {
                        showManualEntry.toggle()
                    }
                    .disabled(cameraUnavailable)
                }
            }
        }
    }

    private var cameraScannerView: some View {
        ZStack {
            CameraQRView(
                onCode: { code in
                    onScanned(code)
                    dismiss()
                },
                onUnavailable: {
                    cameraUnavailable = true
                }
            )
            .ignoresSafeArea()

            VStack(spacing: 20) {
                Spacer()
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.92), lineWidth: 3)
                    .frame(width: 248, height: 248)
                    .background(Color.clear)
                    .shadow(color: .black.opacity(0.4), radius: 16)
                Text("Point your iPhone at the BlinkDive QR code on your computer.")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                Spacer()
            }
        }
    }

    private var manualEntryView: some View {
        Form {
            Section {
                Text("Paste the Pairing v1 JSON shown by BlinkDive on your computer (LAN private IPv4 + TLS SHA-256 fingerprint).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextEditor(text: $manualJSON)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 140)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Pairing v1 JSON")
            }

            Section {
                Button {
                    if let pasted = UIPasteboard.general.string {
                        manualJSON = pasted
                    }
                } label: {
                    Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                }

                Button {
                    onScanned(manualJSON)
                    dismiss()
                } label: {
                    Text("Connect with Pinned TLS")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(manualJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var hasDeliveredCode = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            DispatchQueue.main.async { [weak self] in
                self?.onUnavailable?()
            }
            return
        }

        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            DispatchQueue.main.async { [weak self] in
                self?.onUnavailable?()
            }
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        output.metadataObjectTypes = [.qr]

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.addSublayer(preview)
        previewLayer = preview

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.session.stopRunning()
            }
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !hasDeliveredCode,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              obj.type == .qr,
              let value = obj.stringValue else { return }
        hasDeliveredCode = true
        session.stopRunning()
        onCode?(value)
    }
}
