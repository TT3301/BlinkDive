import BlinkDiveMobileCore
import SwiftUI

struct DesktopRemoteView: View {
    @EnvironmentObject private var appState: AppState

    private var commandUTF16Count: Int {
        PairingDesktopRequest.normalizeCommand(appState.desktopCommandText).utf16.count
    }

    private var isOverLimit: Bool {
        commandUTF16Count > PairingPayload.maxDesktopCommandUTF16
    }

    var body: some View {
        NavigationStack {
            List {
                Section { ComputerConnection { appState.showQRScanner = true } }

                if appState.isPaired {
                    commandSection
                    quickCommandsSection
                }

                if !appState.desktopHistory.isEmpty {
                    historySection
                }
            }
            .safeAreaPadding(.bottom, TideDock.reservedHeight)
            .navigationTitle("Computer")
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

    private var commandSection: some View {
        Section {
            TextField("e.g. Click Settings then click Dark", text: $appState.desktopCommandText, axis: .vertical)
                .lineLimit(2...4)

            HStack {
                Text("\(commandUTF16Count) / \(PairingPayload.maxDesktopCommandUTF16)")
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
            Text("Command")
        } footer: {
            Text("Review and confirm the command on your PC.")
        }
    }

    private var quickCommandsSection: some View {
        Section("Quick Commands") {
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

    private var historySection: some View {
        Section("Recent Desktop Commands") {
            ForEach(appState.desktopHistory) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        statusIcon(entry.status)
                        Text(entry.command)
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        if entry.canRefresh && appState.isPaired {
                            Button {
                                Task { await appState.refreshDesktopCommand(entry.id) }
                            } label: {
                                Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Refresh status")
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
