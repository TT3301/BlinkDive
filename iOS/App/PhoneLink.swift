import BlinkDiveMobileCore
import Foundation
import Security
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

/// Only the user-selected record is read, and only for the local developer session.
private enum PairingRecord {
    private static var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.byte271.blinkdive.device",
         kSecAttrAccount as String: "pair-sealing-key"]
    }
    private static func readKey() -> Data? {
        var query = key
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }
    private static func storeKey(_ data: Data) throws {
        let fields: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let updated = SecItemUpdate(key as CFDictionary, fields as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound,
              SecItemAdd(key.merging(fields) { _, new in new } as CFDictionary, nil) == errSecSuccess
        else { throw PhoneIssue.untrusted }
    }
    // A pairing plist can exceed the practical size of a Keychain item.
    // Use a device-only key, file protection and an atomic, non-backed-up file.
    private static var document: URL {
        URL.applicationSupportDirectory.appending(path: "Device", directoryHint: .isDirectory)
            .appending(path: "session.sealed")
    }

    static func read() -> Data? {
        guard let raw = readKey(), raw.count == 32,
              let data = try? Data(contentsOf: document),
              let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        return try? AES.GCM.open(box, using: SymmetricKey(data: raw))
    }

    static func store(_ data: Data) throws {
        var folder = document.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        if readKey() == nil {
            let newKey = SymmetricKey(size: .bits256)
            try storeKey(newKey.withUnsafeBytes { Data($0) })
        }
        guard let secret = readKey(), secret.count == 32,
              let sealed = try AES.GCM.seal(data, using: SymmetricKey(data: secret)).combined else {
            throw PhoneIssue.untrusted
        }
        try sealed.write(to: document, options: [.atomic, .completeFileProtection])
        guard read() == data else { throw PhoneIssue.untrusted }
    }

    static func remove() {
        SecItemDelete(key as CFDictionary)
        try? FileManager.default.removeItem(at: document)
    }
}

private final class HostRun: @unchecked Sendable {
    private let lock = NSLock()
    private var failure = 0
    let id: UInt64
    init(_ id: UInt64) { self.id = id }
    var error: Int { lock.withLock { failure } }
    func fail(_ code: Int) { lock.withLock { if failure == 0 { failure = code } } }
    func stop() {
        fail(11)
        #if !targetEnvironment(simulator)
        bd_cancel(id)
        #endif
    }
}

private func launchHost(record: Data, owner: String, channel: String, id: UInt64) -> Int {
    #if targetEnvironment(simulator)
    return 12
    #else
    return record.withUnsafeBytes { bytes in
        Int(bd_device(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, owner, channel, id, { job, phase in
            Task { @MainActor in DeviceControl.shared.advance(job, Int(phase)) }
        }))
    }
    #endif
}

@MainActor
final class DeviceControl: ObservableObject {
    static let shared = DeviceControl()
    @Published private(set) var hasRecord = PairingRecord.read() != nil
    @Published private(set) var checked = false
    @Published private(set) var verified = false
    @Published private(set) var busy = false
    @Published private(set) var failure: Int?
    @Published private(set) var result = ""
    @Published private(set) var scene: PhoneScene?
    @Published private(set) var stoppedStep = 0
    @Published private(set) var lastCheck: Date?
    @Published private(set) var step = 0
    @Published private(set) var stage = 0
    private struct Standby {
        let run: HostRun
        let listener: DeviceListener
        let started: TimeInterval
        let expires: TimeInterval
    }
    private var warm: Standby?
    private var idleClose: Task<Void, Never>?
    private var isLiveRun = false
    private var active: HostRun?
    private let approvalKey = "blinkdive.verified.local.navigation"
    var canNavigate: Bool { verified || (hasRecord && UserDefaults.standard.bool(forKey: approvalKey)) }

    func closeLive() {
        idleClose?.cancel()
        idleClose = nil
        warm?.run.stop()
        warm = nil
        if isLiveRun, let run = active {
            run.stop()
            end(run)
        }
    }

    func advance(_ id: UInt64, _ stage: Int) {
        guard active?.id == id else { return }
        self.stage = max(self.stage, stage)
    }

    private var sequence: UInt64 = 0
    private var background: UIBackgroundTaskIdentifier = .invalid
    let expiration = ProvisioningProfile.installedExpiration()
    #if targetEnvironment(simulator)
    private let harness = ProcessInfo.processInfo.environment["BLINK_UI_CHANNEL"].flatMap(DeviceTicket.init)
    private let reviewHarness = ProcessInfo.processInfo.environment["BLINK_REVIEW_CHANNEL"].flatMap(DeviceTicket.init)
    var simulated: Bool { true }
    #else
    private let harness: DeviceTicket? = nil
    private let reviewHarness: DeviceTicket? = nil
    var simulated: Bool { false }
    #endif
    var canCheck: Bool { hasRecord || harness != nil }
    var owner: String { Bundle.main.bundleIdentifier ?? "com.byte271.blinkdive.ios" }

    func importRecord(_ url: URL) {
        guard !busy else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            guard url.isFileURL, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  (64...524288).contains(size) else { throw PhoneIssue.invalid }
            let data = try Data(contentsOf: url)
            guard launchHost(record: data, owner: owner, channel: "", id: 0) == 0 else { throw PhoneIssue.invalid }
            closeLive()
            UserDefaults.standard.removeObject(forKey: approvalKey)
            try PairingRecord.store(data)
            hasRecord = true
            invalidate()
            Task { await check() }
        } catch { invalidate(); failure = 2 }
    }

    func forget() {
        guard !busy else { return }
        closeLive()
        UserDefaults.standard.removeObject(forKey: approvalKey)
        PairingRecord.remove()
        hasRecord = PairingRecord.read() != nil
        invalidate()
        if hasRecord { failure = 2 }
    }

    private func invalidate() {
        checked = false
        verified = false
        result = ""
        failure = nil
        lastCheck = nil
        step = 0
        scene = nil
        stoppedStep = 0
    }

    func resumed() {
        if !busy, let lastCheck, Date().timeIntervalSince(lastCheck) > 300 { invalidate() }
    }

    private func begin(reusing: HostRun? = nil, live: Bool = false) throws -> (HostRun, Data) {
        guard !busy else { throw PhoneIssue.busy }
        if !live { closeLive() }
        let data = PairingRecord.read() ?? Data()
        guard !data.isEmpty || harness != nil else { invalidate(); failure = simulated ? 12 : 1; throw PhoneIssue.disconnected }
        sequence &+= 1
        let run = reusing ?? HostRun(sequence)
        isLiveRun = live
        active = run
        stage = 2
        failure = nil
        step = 0
        result = ""
        scene = nil
        stoppedStep = 0
        busy = true
        background = UIApplication.shared.beginBackgroundTask(withName: "BlinkDive device check") { [weak self] in
            Task { @MainActor in if self?.active === run { self?.cancel() } }
        }
        return (run, data)
    }

    private func end(_ run: HostRun) {
        guard active === run else { return }
        active = nil
        isLiveRun = false
        stage = 0
        busy = false
        if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
    }

    func cancel() {
        guard let run = active else { return }
        run.stop()
        invalidate()
        failure = 11
        end(run)
    }

    func check() async {
        guard !busy else { return }
        invalidate()
        guard let (run, data) = try? begin() else { return }
        defer { end(run) }
        let bundle = owner
        let code: Int
        if harness != nil { code = 0 }
        else {
            code = await Task.detached {
                launchHost(record: data, owner: bundle, channel: "", id: run.id)
            }.value
        }
        guard active === run else { return }
        lastCheck = Date()
        checked = code == 0
        failure = checked ? nil : code
    }

    func verify() async {
        guard checked, !busy else { return }
        _ = try? await execute(.verification, qualifying: true)
    }

    func execute(_ plan: PhonePlan, qualifying: Bool = false, navigation: LiveNavigation? = nil,
                 onProgress: (@MainActor @Sendable (Int) -> Void)? = nil) async throws -> DeviceReceipt {
        try Task.checkCancellation()
        resumed()
        guard !busy else { throw PhoneIssue.busy }
        if let navigation {
            guard !qualifying, canNavigate, navigation.plan == plan else { throw PhoneIssue.disconnected }
        } else {
            guard checked && (qualifying ? plan == .verification : verified) else { throw PhoneIssue.disconnected }
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let prior = warm, navigation == nil || prior.run.error != 0 || prior.expires <= now || now - prior.started > 175 {
            closeLive()
        }
        let prior = warm
        let (run, data) = try begin(reusing: prior?.run, live: navigation != nil)
        let order = sequence
        idleClose?.cancel()
        warm = nil
        defer { end(run) }
        let bundle = owner
        var simulation = qualifying ? harness : (reviewHarness ?? harness)
        #if targetEnvironment(simulator)
        if navigation != nil {
            simulation = ProcessInfo.processInfo.environment["BLINK_LIVE_CHANNEL"].flatMap(DeviceTicket.init)
        }
        #endif
        if qualifying { verified = false }
        do {
            let listener = try prior?.listener ?? DeviceListener(ticket: simulation, interrupted: { run.error != 0 })
            if simulation == nil && prior == nil {
                let text = (navigation == nil ? "" : "live|") + listener.ticket.text
                Task.detached {
                    let code = launchHost(record: data, owner: bundle, channel: text, id: run.id)
                    if code != 0 || navigation != nil { run.fail(code == 0 ? 9 : code) }
                }
            }
            let receipt = try await Task.detached {
                try listener.receive(plan: plan, owner: bundle, live: navigation) { index in
                    Task { @MainActor in
                        // Warm Live runs share a host. A delayed callback from
                        // the previous order must never advance the new one.
                        let control = DeviceControl.shared
                        guard control.active === run, control.sequence == order,
                              index + 1 > control.step else { return }
                        control.step = index + 1
                        onProgress?(index)
                    }
                }
            }.value
            guard active === run, !Task.isCancelled else { throw CancellationError() }
            lastCheck = Date()
            stoppedStep = receipt.count
            scene = receipt.scene
            guard receipt.verifies(plan) else {
                failure = ["ambiguous": 14, "missing": 15, "blocked": 16, "target": 17][receipt.fault ?? ""] ?? 13
                throw PhoneIssue.rejected
            }
            if let navigation {
                let expires = ProcessInfo.processInfo.systemUptime + 38
                warm = Standby(run: run, listener: listener, started: prior?.started ?? now, expires: expires)
                idleClose = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(38)) } catch { return }
                    guard let self, self.warm?.expires == expires else { return }
                    self.closeLive()
                }
                checked = true
                if navigation.destination != .serial { result = receipt.label }
            } else {
                result = receipt.label + (receipt.value.isEmpty ? "" : " · " + receipt.value)
            }
            if qualifying {
                for _ in 0..<25 where receipt.returned && UIApplication.shared.applicationState != .active {
                    try await Task.sleep(for: .milliseconds(80))
                }
                guard active === run else { throw CancellationError() }
                guard receipt.returned, UIApplication.shared.applicationState == .active else {
                    failure = 18
                    throw PhoneIssue.rejected
                }
                verified = true
                if !simulated { UserDefaults.standard.set(true, forKey: approvalKey) }
            }
            return receipt
        } catch {
            if active === run {
                verified = false
                if failure == nil {
                    failure = run.error == 0 ? ((error as? PhoneIssue) == .timeout ? 10 : 9) : run.error
                    if [2, 4, 7, 8].contains(run.error) { UserDefaults.standard.removeObject(forKey: approvalKey) }
                    checked = false
                }
                run.stop()
            }
            throw error
        }
    }
}

struct DeviceSetup: View {
    @ObservedObject var device: DeviceControl
    @State private var picking = false
    @State private var confirmingRemoval = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale
    private var chinese: Bool { locale.language.languageCode?.identifier == "zh" }
    private func t(_ zh: String, _ en: String) -> String { chinese ? zh : en }

    static func explanation(_ failure: Int?, chinese: Bool) -> String {
        func t(_ zh: String, _ en: String) -> String { chinese ? zh : en }
        return switch failure {
        case 1: t("先导入这台 iPhone 的配对文件。", "Import this iPhone’s pairing file.")
        case 2: t("无法读取或存储配对文件。请解锁并重新选择有效的本机配对文件。", "Unlock and select a valid pairing file for this iPhone.")
        case 3: t("本机开发服务未响应。请开启 LocalDevVPN 并允许本地网络。", "Enable LocalDevVPN and allow local network access.")
        case 4: t("无法建立受信任会话。请解锁，在电脑上重新信任设备并更新配对文件。", "Unlock, trust this device again on your computer and replace the pairing file.")
        case 5: t("开发者模式关闭或不可用。前往设置 › 隐私与安全性 › 开发者模式，重启并确认。", "Enable Developer Mode in Settings › Privacy & Security. Restart and confirm.")
        case 6: t("未检测到开发者镜像。将 iPhone 连接到 Mac，在 Xcode 的设备窗口等待准备完成。重启后可能需要重复。", "Connect to Xcode and wait for device preparation. The developer image may need preparing again after restart.")
        case 7: t("未找到可用的 BlinkDive Runner。请使用同一签名团队安装随附的执行器。", "Install the accompanying BlinkDive Runner using the same signing team.")
        case 8: t("检测到多个执行器。请只保留一个同版本的 BlinkDive Runner。", "Keep one matching installation of BlinkDive Runner.")
        case 9: t("自动化会话未启动。核对执行器签名、开发者镜像及设置 › 开发者 › 启用 UI 自动化。解锁后再次验证。", "Check Runner signing, developer image and Settings › Developer › Enable UI Automation. Unlock and retry.")
        case 10: t("检查超时。重新连接回环并重试。若已执行，请先检查屏幕。", "Timed out. Reconnect the loopback. Check for partial effects before retrying.")
        case 11: t("已停止。已发出的动作无法撤销，请检查屏幕。", "Stopped. Check for partial effects before retrying.")
        case 12: t("模拟器需要从 Xcode 运行界面测试。", "Run the UI test from Xcode for Simulator.")
        case 14: t("存在多个同名控件，请缩小目标范围。", "Several controls matched. Refine the target.")
        case 15: t("未找到目标，请检查界面语言和当前页面。", "Control missing. Check the device language and current page.")
        case 16: t("遇到系统弹窗或敏感操作。请手动处理。", "Handle the alert or sensitive action yourself.")
        case 17: t("目标应用不在前台，已停止。", "Target app not in front. Stopped.")
        case 18: t("未能确认返回本应用。请重新验证。", "Return to BlinkDive could not be confirmed. Verify again.")
        default: t("无法从屏幕核对目标值。请检查当前界面。", "Could not verify the requested value on screen.")
        }
    }

    private func row(_ code: Int, _ title: String, _ detail: String) -> some View {
        let failure = device.failure ?? 0
        let failed = (code == failure || (code == 7 && failure == 8) || (code == 9 && failure >= 9))
        let done = code == 2 ? device.hasRecord : (code == 9 ? device.verified :
                        (!device.simulated && (device.checked || device.stage > code || (failure > code && failure <= 9))))
        let stageLabel = device.busy && device.stage == code ? t("正在检查", "Checking") :
            failed ? t("检查失败", "Failed") : done ? t("已通过", "Passed") : t("尚未检查", "Not checked")
        return HStack(alignment: .top, spacing: 12) {
            if device.busy && device.stage == code {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: failed ? "exclamationmark.circle.fill" : done ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(failed ? Color.orange : done ? Color.teal : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(stageLabel))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(device.verified ? t("跨应用控制已验证", "Control verified") :
                            device.checked ? t("环境检查通过，等待实测", "Environment checked. Verify control.") :
                            t("设置跨应用控制", "Set up control"), systemImage: "iphone.gen3.radiowaves.left.and.right")
                        .font(.headline).foregroundStyle(.teal)
                    if device.simulated { Text(t("模拟器测试环境，无法代表真机授权。", "Simulator test only. No physical-device authorization.")).font(.footnote) }
                    if let expiry = device.expiration {
                        LabeledContent(t("主应用描述文件到期", "App profile expires"), value: expiry.formatted(date: .abbreviated, time: .omitted))
                    }
                    if device.failure != nil { Text(Self.explanation(device.failure, chinese: chinese)).foregroundStyle(.orange).accessibilityIdentifier("setup.issue") }
                    if !device.result.isEmpty {
                        Text(device.result).font(.headline).accessibilityIdentifier("setup.result")
                    }
                    if let date = device.lastCheck {
                        Text(date, style: .time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Section {
                    row(2, t("设备配对", "Device pairing"), t("用 USB 连接 Mac，运行 BlinkDive-Pair 并确认信任。隔空投送 .mobiledevicepairing 到本机后导入。配对文件仅在本机加密保存，导入后请删除原件。", "Connect via USB, run BlinkDive-Pair on your Mac and confirm Trust. AirDrop the .mobiledevicepairing file to this iPhone. Encrypted on this device. Delete the originals after import."))
                    if !device.simulated {
                        Button(device.hasRecord ? t("更换配对文件", "Replace pairing file") : t("导入配对文件", "Import pairing file")) { picking = true }
                        if device.hasRecord {
                            Button(t("移除本机配对文件", "Forget pairing file"), role: .destructive) {
                                confirmingRemoval = true
                            }
                            .confirmationDialog(t("移除本机配对文件吗", "Forget pairing file?"),
                                                isPresented: $confirmingRemoval, titleVisibility: .visible) {
                                Button(t("移除", "Forget"), role: .destructive) { device.forget() }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text(t("重新控制需要再次导入并验证配对文件。此操作不会撤销系统信任。",
                                       "Import and verify the file again to restore control. This doesn’t revoke system trust."))
                            }
                        }
                    }
                    row(3, t("本机回环", "Local loopback"), t("启动 LocalDevVPN，将 10.7.0.1 指向本机。无需配置远程服务器。", "Start LocalDevVPN to route 10.7.0.1 back to this iPhone."))
                    row(4, t("信任本机", "Trust session"), t("解锁 iPhone，确认配对记录仍然有效。", "Unlock this iPhone to verify the pairing session."))
                    row(5, t("开发者模式", "Developer Mode"), t("设置 › 隐私与安全性 › 开发者模式，重启后确认。", "Settings › Privacy & Security › Developer Mode. Restart and confirm."))
                    row(6, t("开发者镜像", "Developer image"), t("首次使用请连接 Mac，在 Xcode 设备窗口完成准备。", "Prepare the iPhone in Xcode’s device window on a Mac."))
                    row(7, t("BlinkDive 执行器", "BlinkDive Runner"), t("用同一个团队签名安装 Runner，让 BlinkDive 启动它。", "Sign and install Runner with the same team. BlinkDive starts it."))
                    row(9, t("UI 自动化实测", "UI automation test"), t("设置 › 开发者 › 启用 UI 自动化。实测将打开设置、轻点通用与关于本机、读取 iOS 版本并返回。", "Enable UI Automation under Developer in Settings. The test opens Settings, taps General and About, reads iOS Version and returns."))
                }.disabled(device.busy)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    if device.busy {
                        ProgressView(device.step == 0 ? t("正在检查设备…", "Checking device…") : t("正在验证…", "Verifying…"))
                        Button("Stop", role: .destructive) { device.cancel() }
                    } else {
                        if device.checked {
                            Button(t("打开设置并验证控制", "Open Settings and verify control")) {
                                Task { await device.verify() }
                            }.buttonStyle(.borderedProminent).accessibilityIdentifier("setup.verify")
                        }
                        Button(t("检测环境", "Check environment")) {
                            Task { await device.check() }
                        }.disabled(!device.canCheck).accessibilityIdentifier("setup.check")
                    }
                }.frame(maxWidth: .infinity).padding().background(.regularMaterial)
            }
            .navigationTitle(t("控制环境", "Device setup")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { dismiss() }.disabled(device.busy).accessibilityIdentifier("setup.close")
            }
            .interactiveDismissDisabled(device.busy)
            .fileImporter(isPresented: $picking, allowedContentTypes: [.data]) { result in
                if case .success(let url) = result { device.importRecord(url) }
            }
            .onChange(of: phase) { _, new in
                if new == .active, device.canCheck, !device.busy, !device.verified, (device.failure ?? 0) < 9 { Task { await device.check() } }
            }
        }
    }
}
