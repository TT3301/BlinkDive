import AppKit
import DiveCore
import SwiftUI

@MainActor
final class UpdateWindowController {
    private var window: NSWindow?
    private let release: AppReleaseInfo
    private let currentVersion: AppSemVer
    private let language: AppUILanguage
    private let onSkipVersion: (String) -> Void
    private let onQuitForInstall: () -> Void

    init(
        release: AppReleaseInfo,
        currentVersion: AppSemVer,
        language: AppUILanguage,
        onSkipVersion: @escaping (String) -> Void,
        onQuitForInstall: @escaping () -> Void
    ) {
        self.release = release
        self.currentVersion = currentVersion
        self.language = language
        self.onSkipVersion = onSkipVersion
        self.onQuitForInstall = onQuitForInstall
    }

    func show() {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = UpdateSheetView(
            release: release,
            currentVersion: currentVersion,
            language: language,
            onSkip: { [weak self] tag in
                self?.onSkipVersion(tag)
                self?.close()
            },
            onLater: { [weak self] in
                self?.close()
            },
            onQuitForInstall: { [weak self] in
                self?.onQuitForInstall()
            }
        )
        let host = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: host)
        win.title = "BlinkDive Update"
        win.styleMask = [.titled, .closable, .fullSizeContentView]
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.setContentSize(NSSize(width: 500, height: 470))
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = win
    }

    func close() {
        window?.orderOut(nil)
        window?.close()
        window = nil
    }
}

private final class UpdateDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    var onProgress: ((Int64, Int64) -> Void)?
    private var continuation: CheckedContinuation<URL, Error>?
    private var session: URLSession?

    func download(url: URL) async throws -> URL {
        guard AppUpdater.isAllowedURL(url) else {
            throw NSError(domain: "BlinkDiveUpdater", code: 1, userInfo: [NSLocalizedDescriptionKey: "Blocked download URL from unexpected host."])
        }
        return try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = 30
            cfg.timeoutIntervalForResource = 300
            let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
            self.session = sess
            sess.downloadTask(with: url).resume()
        }
    }

    func cancel() {
        session?.invalidateAndCancel()
        if let cont = continuation {
            continuation = nil
            cont.resume(throwing: CancellationError())
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        onProgress?(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        if let finalURL = downloadTask.response?.url, !AppUpdater.isAllowedURL(finalURL) {
            let err = NSError(domain: "BlinkDiveUpdater", code: 2, userInfo: [NSLocalizedDescriptionKey: "Blocked redirect target from unexpected host."])
            finish(.failure(err))
            return
        }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let err = NSError(domain: "BlinkDiveUpdater", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Download failed with HTTP \(http.statusCode)."])
            finish(.failure(err))
            return
        }
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("BlinkDiveUpdate-\(UUID().uuidString).zip")
        do {
            try? FileManager.default.removeItem(at: tempCopy)
            try FileManager.default.copyItem(at: location, to: tempCopy)
            finish(.success(tempCopy))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let cont = continuation else { return }
        continuation = nil
        session?.finishTasksAndInvalidate()
        session = nil
        switch result {
        case .success(let url): cont.resume(returning: url)
        case .failure(let err): cont.resume(throwing: err)
        }
    }
}

private struct UpdateSheetView: View {
    let release: AppReleaseInfo
    let currentVersion: AppSemVer
    let language: AppUILanguage
    let onSkip: (String) -> Void
    let onLater: () -> Void
    let onQuitForInstall: () -> Void

    @State private var installing = false
    @State private var progress: Double = 0
    @State private var statusLine = ""
    @State private var percentLine = ""
    @State private var errorLine = ""
    @State private var activeDownloader: UpdateDownloader?

    private func t(_ en: String, _ zhHant: String, _ zhHans: String) -> String {
        switch language.resolved {
        case .zhHant: return zhHant
        case .zhHans: return zhHans
        default: return en
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Sky-blue radial header
            ZStack {
                LinearGradient(
                    colors: [Color(red: 14/255, green: 165/255, blue: 233/255).opacity(0.22), Color.clear],
                    startPoint: .top, endPoint: .bottom
                )
                VStack(spacing: 8) {
                    Text(t("SOFTWARE UPDATE", "軟體更新", "软件更新"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 56/255, green: 189/255, blue: 248/255))
                        .tracking(1.1)
                    Text(t("A new version is available", "發現新版本", "发现新版本"))
                        .font(.system(size: 22, weight: .semibold))
                    HStack(spacing: 8) {
                        Text("v\(currentVersion.description)")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text("→")
                            .foregroundStyle(.secondary)
                        Text(release.tagName)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(red: 56/255, green: 189/255, blue: 248/255))
                    }
                    HStack(spacing: 10) {
                        if let asset = release.platformAsset {
                            Label("\(asset.name) · \(AppUpdater.formatBytes(asset.sizeBytes))", systemImage: "shippingbox")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        if release.checksumAsset != nil {
                            Label(t("SHA-256 verified", "SHA-256 校驗", "SHA-256 校验"), systemImage: "checkmark.shield")
                                .font(.system(size: 11))
                                .foregroundStyle(Color(red: 62/255, green: 207/255, blue: 142/255))
                        }
                    }
                }
                .padding(.top, 26)
                .padding(.bottom, 16)
            }
            .frame(maxWidth: .infinity)

            Divider()

            // Release notes
            ScrollView {
                Text(release.notes.isEmpty
                     ? t("Stability fixes and experience improvements.", "穩定性修正與體驗改進。", "稳定性修复与体验改进。")
                     : release.notes)
                    .font(.system(size: 12.5))
                    .lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
            }
            .frame(maxHeight: .infinity)

            if installing {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(statusLine)
                            .font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text(percentLine)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            }

            if !errorLine.isEmpty {
                Text(errorLine)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.red)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Divider()

            // Footer buttons
            HStack(spacing: 8) {
                if !installing {
                    Button(t("Skip this version", "略過此版本", "跳过此版本")) {
                        onSkip(release.tagName)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    Button(t("Open release page", "開啟發布頁面", "打开发布页面")) {
                        if AppUpdater.isAllowedURL(release.htmlURL) {
                            NSWorkspace.shared.open(release.htmlURL)
                        }
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
                if installing {
                    Button(t("Cancel", "取消", "取消")) {
                        activeDownloader?.cancel()
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button(t("Later", "稍後再說", "稍后再说")) {
                        onLater()
                    }
                    .buttonStyle(.bordered)
                    Button(release.platformAsset != nil
                           ? t("Update & restart", "立即更新並重啟", "立即更新并重启")
                           : t("Open GitHub", "前往 GitHub", "前往 GitHub")) {
                        startUpdate()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 500, height: 470)
    }

    private func startUpdate() {
        guard let asset = release.platformAsset else {
            if AppUpdater.isAllowedURL(release.htmlURL) {
                NSWorkspace.shared.open(release.htmlURL)
            }
            onLater()
            return
        }
        installing = true
        errorLine = ""
        progress = 0
        statusLine = t("Downloading update…", "正在下載更新…", "正在下载更新…")
        percentLine = "0%"

        Task {
            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("BlinkDiveUpdate-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                let downloader = UpdateDownloader()
                downloader.onProgress = { written, total in
                    Task { @MainActor in
                        if total > 0 {
                            let ratio = min(1.0, max(0.0, Double(written) / Double(total)))
                            progress = ratio
                            percentLine = "\(Int(ratio * 100))%  (\(AppUpdater.formatBytes(written)) / \(AppUpdater.formatBytes(total)))"
                        } else {
                            percentLine = AppUpdater.formatBytes(written)
                        }
                    }
                }
                await MainActor.run { activeDownloader = downloader }
                let downloadedZip = try await downloader.download(url: asset.downloadURL)

                // Verify SHA-256 against the required SHA256SUMS asset
                guard let checksumAsset = release.checksumAsset else {
                    throw NSError(domain: "BlinkDiveUpdater", code: 7, userInfo: [NSLocalizedDescriptionKey: t(
                        "This release has no SHA256SUMS file. Update cancelled for your safety.",
                        "此版本缺少 SHA256SUMS 校驗檔，已取消安裝以確保安全。",
                        "此版本缺少 SHA256SUMS 校验文件，已取消安装以确保安全。"
                    )])
                }
                await MainActor.run {
                    statusLine = t("Verifying integrity (SHA-256)…", "正在驗證完整性（SHA-256）…", "正在验证完整性（SHA-256）…")
                }
                let sumDownloader = UpdateDownloader()
                let sumFile = try await sumDownloader.download(url: checksumAsset.downloadURL)
                let sumText = try String(contentsOf: sumFile, encoding: .utf8)
                let sums = AppUpdater.parseSha256Sums(sumText)
                try? FileManager.default.removeItem(at: sumFile)
                let safeName = URL(fileURLWithPath: asset.name).lastPathComponent.lowercased()
                guard let expected = sums[safeName] else {
                    throw NSError(domain: "BlinkDiveUpdater", code: 7, userInfo: [NSLocalizedDescriptionKey: t(
                        "SHA256SUMS does not list the update file. Update cancelled for your safety.",
                        "SHA256SUMS 中沒有此更新檔的記錄，已取消安裝以確保安全。",
                        "SHA256SUMS 中没有此更新文件的记录，已取消安装以确保安全。"
                    )])
                }
                let actual = try AppUpdater.sha256Hex(of: downloadedZip)
                if actual.lowercased() != expected.lowercased() {
                    try? FileManager.default.removeItem(at: downloadedZip)
                    throw NSError(
                        domain: "BlinkDiveUpdater",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: t(
                            "SHA-256 checksum mismatch. Update cancelled for your safety.",
                            "SHA-256 校驗不符，已取消安裝以確保安全。",
                            "SHA-256 校验不符，已取消安装以确保安全。"
                        )]
                    )
                }

                // Extract using macOS ditto (preserves code signatures, symlinks, xattrs)
                await MainActor.run {
                    statusLine = t("Extracting package…", "正在解壓縮更新…", "正在解压更新…")
                    progress = 1.0
                }
                let extractDir = workDir.appendingPathComponent("extracted", isDirectory: true)
                try validateArchiveEntryNames(downloadedZip)
                let ditto = Process()
                ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                ditto.arguments = ["-x", "-k", downloadedZip.path, extractDir.path]
                try ditto.run()
                ditto.waitUntilExit()
                try? FileManager.default.removeItem(at: downloadedZip)
                guard ditto.terminationStatus == 0 else {
                    throw NSError(domain: "BlinkDiveUpdater", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to unpack update archive."])
                }
                try validateExtractedTree(extractDir)

                guard let newApp = findAppBundle(in: extractDir) else {
                    throw NSError(domain: "BlinkDiveUpdater", code: 5, userInfo: [NSLocalizedDescriptionKey: "Update archive did not contain BlinkDive.app."])
                }

                try validateExtractedTree(newApp)
                let currentAppURL = Bundle.main.bundleURL
                guard currentAppURL.pathExtension == "app" else {
                    throw NSError(domain: "BlinkDiveUpdater", code: 6, userInfo: [NSLocalizedDescriptionKey: "Auto-install requires running from BlinkDive.app."])
                }

                await MainActor.run {
                    statusLine = t("Installing & restarting…", "正在安裝並重新啟動…", "正在安装并重启…")
                }

                let pid = ProcessInfo.processInfo.processIdentifier
                let scriptURL = workDir.appendingPathComponent("apply-update.sh")
                let needsAdmin = !FileManager.default.isWritableFile(atPath: currentAppURL.deletingLastPathComponent().path)
                let sh = """
                #!/bin/sh
                set -e
                PID=\(pid)
                SRC='\(shellEscape(newApp.path))'
                DST='\(shellEscape(currentAppURL.path))'
                TMP='\(shellEscape(workDir.path))'
                for i in $(seq 1 120); do
                  kill -0 "$PID" 2>/dev/null || break
                  sleep 0.25
                done
                sleep 0.35
                rm -rf "$DST"
                /usr/bin/ditto "$SRC" "$DST"
                /usr/bin/xattr -dr com.apple.quarantine "$DST" 2>/dev/null || true
                /usr/bin/open "$DST"
                sleep 2
                rm -rf "$TMP"
                """
                try sh.write(to: scriptURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

                if needsAdmin {
                    let appleScript = "do shell script \"/bin/sh '\(appleScriptEscape(scriptURL.path))' >/dev/null 2>&1 &\" with administrator privileges"
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                    proc.arguments = ["-e", appleScript]
                    try proc.run()
                } else {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/bin/sh")
                    proc.arguments = ["-c", "/bin/sh '\(shellEscape(scriptURL.path))' >/dev/null 2>&1 &"]
                    try proc.run()
                }

                await MainActor.run {
                    onQuitForInstall()
                }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: workDir)
                await MainActor.run {
                    installing = false
                    activeDownloader = nil
                    errorLine = t("Update cancelled.", "已取消更新。", "已取消更新。")
                }
            } catch {
                try? FileManager.default.removeItem(at: workDir)
                await MainActor.run {
                    installing = false
                    activeDownloader = nil
                    errorLine = error.localizedDescription
                }
            }
        }
    }

    private func validateArchiveEntryNames(_ zip: URL) throws {
        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        list.arguments = ["-Z1", zip.path]
        let pipe = Pipe()
        list.standardOutput = pipe
        list.standardError = FileHandle.nullDevice
        try list.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        list.waitUntilExit()
        guard list.terminationStatus == 0 else {
            throw NSError(domain: "BlinkDiveUpdater", code: 8, userInfo: [NSLocalizedDescriptionKey: t(
                "Failed to inspect the update archive. Update cancelled for your safety.",
                "無法檢查更新壓縮檔，已取消安裝以確保安全。",
                "无法检查更新压缩包，已取消安装以确保安全。"
            )])
        }
        let text = String(decoding: data, as: UTF8.self)
        for raw in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let name = String(raw)
            guard !name.isEmpty else { continue }
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            if name.hasPrefix("/") || name.contains("\\") || parts.contains("..") || name.rangeOfCharacter(from: .controlCharacters) != nil {
                throw NSError(domain: "BlinkDiveUpdater", code: 8, userInfo: [NSLocalizedDescriptionKey: t(
                    "The update archive contains an unsafe path. Update cancelled for your safety.",
                    "更新壓縮檔含有不安全的路径，已取消安裝以確保安全。",
                    "更新压缩包包含不安全的路径，已取消安装以确保安全。"
                )])
            }
        }
    }

    private func validateExtractedTree(_ root: URL) throws {
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        var traversalError: Error?
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey],
            options: [], errorHandler: { _, error in traversalError = error; return false })
        else { throw CocoaError(.fileReadUnknown) }
        for case let url as URL in en {
            if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                let destination = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
                guard !destination.hasPrefix("/"), FileManager.default.fileExists(atPath: url.path)
                else { throw CocoaError(.fileReadInvalidFileName) }
            }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
            if resolved != rootPath && !resolved.hasPrefix(rootPath + "/") {
                throw NSError(domain: "BlinkDiveUpdater", code: 8, userInfo: [NSLocalizedDescriptionKey: t(
                    "The update archive contains an unsafe link. Update cancelled for your safety.",
                    "更新壓縮檔含有不安全的連結，已取消安裝以確保安全。",
                    "更新压缩包包含不安全的链接，已取消安装以确保安全。"
                )])
            }
        }
        if let traversalError { throw traversalError }
    }

    private func findAppBundle(in root: URL) -> URL? {
        let rootPath = root.resolvingSymlinksInPath().standardizedFileURL.path
        guard let en = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return nil }
        for case let url as URL in en {
            if url.lastPathComponent == "BlinkDive.app" {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
                guard resolved == rootPath || resolved.hasPrefix(rootPath + "/") else { continue }
                return url
            }
        }
        return nil
    }

    private func shellEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "'", with: "'\\''")
    }

    private func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "'", with: "'\\''")
    }
}
