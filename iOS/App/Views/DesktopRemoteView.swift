import BlinkDiveMobileCore
import SwiftUI

struct DesktopRemoteView: View {
    @EnvironmentObject private var appState: AppState

    private var commandUTF16Count: Int {
        appState.desktopCommandText.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count
    }

    private var isOverLimit: Bool {
        commandUTF16Count > PairingPayload.maxDesktopCommandUTF16
    }

    var body: some View {
        NavigationStack {
            List {
                pairingSection

                if appState.isPaired {
                    commandSection
                    quickCommandsSection
                }

                if !appState.desktopHistory.isEmpty {
                    historySection
                }
            }
            .navigationTitle("Desktop Remote")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        appState.showQRScanner = true
                    } label: {
                        Label("Scan QR", systemImage: "qrcode.viewfinder")
                    }
                }
            }
        }
    }

    private var pairingSection: some View {
        Section {
            if let payload = appState.pairedPayload, appState.isPaired {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Label("Connected (TLS Pinned)", systemImage: "lock.shield.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.green)
                        Spacer()
                        Text("v\(payload.v)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("LAN Address", value: payload.displayAddress)
                        .font(.footnote)
                    LabeledContent("Leaf SHA-256", value: payload.shortFingerprint)
                        .font(.system(.footnote, design: .monospaced))
                    Text("Commands sent to /v1/desktop are previewed on your computer and require local confirmation before executing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)

                Button(role: .destructive) {
                    appState.disconnectPC()
                } label: {
                    Label("Disconnect & Require Re-Scan", systemImage: "xmark.circle")
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Not Paired with a Computer", systemImage: "desktopcomputer.trianglebadge.exclamationmark")
                        .font(.subheadline.weight(.semibold))
                    Text("Open BlinkDive on your Windows PC to show the Pairing v1 QR code. Your iPhone connects over LAN HTTPS with exact TLS leaf certificate pinning and never receives API keys.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button {
                        appState.showQRScanner = true
                    } label: {
                        Label("Scan Desktop QR Code", systemImage: "qrcode.viewfinder")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 4)
            }

            if let banner = appState.pairingStatusBanner {
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Pairing Protocol v1")
        }
    }

    private var commandSection: some View {
        Section {
            TextField("e.g. Click Settings then click Dark", text: $appState.desktopCommandText, axis: .vertical)
                .lineLimit(2...4)

            HStack {
                Text("\(commandUTF16Count) / \(PairingPayload.maxDesktopCommandUTF16) UTF-16")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isOverLimit ? .red : .secondary)
                Spacer()
                Button {
                    Task { _ = await appState.sendDesktopCommand() }
                } label: {
                    if appState.isSendingDesktopCommand {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Send to PC")
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    appState.isSendingDesktopCommand ||
                    commandUTF16Count == 0 ||
                    isOverLimit
                )
            }
        } header: {
            Text("Send Desktop Command (/v1/desktop)")
        } footer: {
            Text("Local BlinkDive desktop commands work even if Codex is not connected on the PC. The PC always asks for local confirmation.")
        }
    }

    private var quickCommandsSection: some View {
        Section("Quick Local Commands") {
            ForEach(["Find Settings", "Scroll down", "Scroll up", "Click Save"], id: \.self) { sample in
                Button {
                    Task { _ = await appState.sendDesktopCommand(sample) }
                } label: {
                    HStack {
                        Text(sample)
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "paperplane")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(appState.isSendingDesktopCommand)
            }
        }
    }

    private var historySection: some View {
        Section("Recent Desktop Commands") {
            ForEach(appState.desktopHistory) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: entry.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(entry.succeeded ? .green : .red)
                        Text(entry.command)
                            .font(.subheadline.weight(.medium))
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
