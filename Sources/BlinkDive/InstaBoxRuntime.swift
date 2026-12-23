import Darwin
import Foundation
import DiveCore

/// Talks to InstaBox through the local CLI when present, otherwise the HTTPS API
/// with an `ibk_` key. API keys stay in the Keychain and are never logged.
enum InstaBoxRuntime {
    static let apiRoot = URL(string: "https://api.instabox.sh/v1")!

    private static var executablePath: String {
        "/opt/homebrew/bin:/usr/local/bin:" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")
    }

    static func findCLI() -> String? {
        let candidates = ["/opt/homebrew/bin/instabox", "/usr/local/bin/instabox"]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        let envPath = executablePath
        for dir in envPath.split(separator: ":") {
            let candidate = String(dir) + "/instabox"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    static func resolvedKey(_ typed: String) -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let stored = KeychainStore.loadInstaBoxKey().trimmingCharacters(in: .whitespacesAndNewlines)
        if !stored.isEmpty { return stored }
        return (ProcessInfo.processInfo.environment["INSTABOX_API_KEY"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func whoami(apiKey: String) async throws -> String {
        if let cli = findCLI() {
            let output = try await runCLI(cli, arguments: ["whoami", "--json"], apiKey: apiKey)
            if let object = try? JSONSerialization.jsonObject(with: output) as? [String: Any] {
                let login = (object["login"] as? String) ?? (object["email"] as? String) ?? (object["name"] as? String)
                let plan = (object["plan"] as? String) ?? "active"
                if let login, !login.isEmpty { return "Signed in as \(login) · \(plan)" }
                return "Signed in · \(plan)"
            }
            return "Signed in to InstaBox."
        }
        guard !apiKey.isEmpty else {
            throw RuntimeError.message("Install the InstaBox CLI or paste an API key.")
        }
        let data = try await apiGET(path: "machines", apiKey: apiKey)
        let count = InstaBoxJSON.machines(from: data).count
        return "API key accepted · \(count) machine\(count == 1 ? "" : "s")."
    }

    static func listMachines(apiKey: String) async throws -> [InstaBoxMachine] {
        if let cli = findCLI() {
            let output = try await runCLI(cli, arguments: ["ls", "--json"], apiKey: apiKey)
            return InstaBoxJSON.machines(from: output)
        }
        guard !apiKey.isEmpty else {
            throw RuntimeError.message("Install the InstaBox CLI (`npm install -g instabox`) or paste an API key.")
        }
        return InstaBoxJSON.machines(from: try await apiGET(path: "machines", apiKey: apiKey))
    }

    static func createMachine(name: String, template: String, apiKey: String) async throws -> InstaBoxMachine {
        let safeName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard safeName.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$"#, options: .regularExpression) != nil else {
            throw RuntimeError.message("Use a short machine name with letters, digits, '.', '_' or '-'.")
        }
        let selector = template.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cli = findCLI() {
            var args = ["create", "--name", safeName, "--json", "--queue"]
            if !selector.isEmpty { args += ["--gpu", selector] }
            let output = try await runCLI(cli, arguments: args, apiKey: apiKey, timeout: 180)
            if let machine = InstaBoxJSON.machines(from: output).first { return machine }
            throw RuntimeError.message("InstaBox created the machine but returned no details.")
        }
        guard !apiKey.isEmpty else {
            throw RuntimeError.message("Creating a machine needs the InstaBox CLI or an API key.")
        }
        var body: [String: Any] = ["name": safeName]
        if !selector.isEmpty { body["gpu"] = selector }
        let data = try await apiPOST(path: "machines", apiKey: apiKey, body: body)
        if let machine = InstaBoxJSON.machines(from: data).first { return machine }
        throw RuntimeError.message("InstaBox did not return the new machine.")
    }

    static func startMachine(_ machine: InstaBoxMachine, apiKey: String) async throws {
        try await mutate(machine, cli: "start", apiSuffix: "start", apiKey: apiKey)
    }

    static func stopMachine(_ machine: InstaBoxMachine, apiKey: String) async throws {
        try await mutate(machine, cli: "stop", apiSuffix: "stop", apiKey: apiKey)
    }

    static func ensureCLI() async throws -> String {
        if let cli = findCLI() { return cli }
        let npmCandidates = ["/opt/homebrew/bin/npm", "/usr/local/bin/npm"]
        guard let npm = npmCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
                ?? which("npm") else {
            throw RuntimeError.message("Install Node.js, then BlinkDive can install the InstaBox CLI for you.")
        }
        _ = try await runCLI(npm, arguments: ["install", "-g", "instabox"], apiKey: "", timeout: 180)
        if let cli = findCLI() { return cli }
        throw RuntimeError.message("InstaBox CLI installed, but BlinkDive still cannot find `instabox` on PATH.")
    }

    static func login(apiKey: String, reuseSession: Bool = false,
                      prompt: @escaping @MainActor @Sendable (String) -> Void) async throws -> String {
        if !apiKey.isEmpty { return try await whoami(apiKey: apiKey) }
        let cli = try await ensureCLI()
        if reuseSession, let account = try? await whoami(apiKey: "") { return account }
        // With --json the device prompt goes to stderr and account details stay on stdout.
        _ = try await runCLI(cli, arguments: ["login", "--json"], apiKey: "", timeout: 180,
                             loginPrompt: prompt)
        return try await whoami(apiKey: "")
    }

    static func gpuServerDirectory() -> URL? {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("gpu-server"),
           FileManager.default.fileExists(atPath: bundled.appendingPathComponent("install-instabox.sh").path) {
            return bundled
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/gpu-server")
        if FileManager.default.fileExists(atPath: cwd.appendingPathComponent("install-instabox.sh").path) {
            return cwd
        }
        return nil
    }

    static func deployModel(machine: InstaBoxMachine, tier: String, port: Int, apiKey: String,
                            progress: @MainActor @Sendable (Int) -> Void) async throws -> String {
        let cli = try await ensureCLI()
        if !machine.isRunning {
            try await startMachine(machine, apiKey: apiKey)
        }
        guard let source = gpuServerDirectory() else {
            throw RuntimeError.message("BlinkDive GPU installer files are missing from this build.")
        }
        guard ["laya", "laya-only", "qwen3-vl-8b-fp8", "qwen3-vl-4b", "qwen3-vl-32b-awq", "asr-only"].contains(tier),
              (1...65535).contains(port) else { throw RuntimeError.message("Invalid GPU model or port.") }
        _ = try await runCLI(
            cli,
            arguments: ["push", machine.displayName, source.path + "/", "/data/blinkdive-ai/src", "-p", "--all"],
            apiKey: apiKey,
            timeout: 180
        )
        // Foreground exec times out after 60 seconds. Model downloads routinely take longer.
        let install = "bash /data/blinkdive-ai/src/install-instabox.sh \(tier) \(port)"
        let result = try await runCLI(
            cli,
            arguments: ["exec", "--background", "--json", machine.displayName, "--", install],
            apiKey: apiKey, timeout: 60)
        guard let job = try JSONSerialization.jsonObject(with: result) as? [String: Any],
              let id = job["jobId"] as? String, !id.isEmpty else {
            throw RuntimeError.message("InstaBox returned no installation job ID.")
        }
        let deadline = ContinuousClock.now + .seconds(1800)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            do {
                _ = try await runCLI(cli, arguments: ["jobs", "wait", machine.displayName, id, "--timeout", "5s"],
                                     apiKey: apiKey, timeout: 20)
                return try await serverBearer(machine: machine, apiKey: apiKey)
            } catch RuntimeError.jobRunning {
                // Only surface known stage numbers. The full installer log can contain pairing data.
                if let log = try? await runCLI(cli, arguments: ["jobs", "logs", machine.displayName, id], apiKey: apiKey) {
                    let output = String(decoding: log, as: UTF8.self)
                    if let stage = (1...5).last(where: { output.contains("==> [\($0)/5]") }) {
                        await progress(stage)
                    }
                }
            }
        }
        throw RuntimeError.message("Installation is still running after 30 minutes. Check InstaBox jobs before retrying.")
    }

    static func serverBearer(machine: InstaBoxMachine, apiKey: String) async throws -> String {
        guard let cli = findCLI() else { throw RuntimeError.message("Install the InstaBox CLI first.") }
        let envData = try await runCLI(
            cli,
            arguments: ["exec", machine.displayName, "--", "grep", "^BLINKDIVE_API_KEY=", "/data/blinkdive-ai/.pairing.env"],
            apiKey: apiKey,
            timeout: 30
        )
        let envText = String(decoding: envData, as: UTF8.self)
        let bearer = envText.split(separator: "\n").compactMap { line -> String? in
            let raw = String(line)
            guard raw.hasPrefix("BLINKDIVE_API_KEY=") else { return nil }
            return String(raw.dropFirst("BLINKDIVE_API_KEY=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }.first ?? ""
        return bearer
    }

    static func benchmarkThroughput(port: Int, bearer: String) async throws -> String {
        guard let url = URL(string: "http://127.0.0.1:\(port)/benchmark/throughput") else {
            throw RuntimeError.message("The local InstaBox tunnel port is invalid.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !bearer.isEmpty { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        request.httpBody = Data(#"{"rounds":8}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RuntimeError.message("The remote speed test did not return a result. Connect the tunnel first.")
        }
        let family = object["family"] as? String ?? "model"
        let p50 = object["p50_ms"] as? Double ?? 0
        let p95 = object["p95_ms"] as? Double ?? 0
        if let decisions = object["decisions_per_sec"] as? Double {
            return String(format: "%@ · %.1f decisions/s · p50 %.0f ms · p95 %.0f ms", family, decisions, p50, p95)
        }
        let tokens = object["tokens_per_sec"] as? Double ?? 0
        return String(format: "%@ · %.1f tok/s · p50 %.0f ms · p95 %.0f ms", family, tokens, p50, p95)
    }

    static func health(port: Int) async -> Data? {
        guard (1...65535).contains(port), let url = URL(string: "http://127.0.0.1:\(port)/health") else { return nil }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              (try? InstaBoxCatalog(health: data)) != nil else { return nil }
        return data
    }

    static func catalog(port: Int, bearer: String, health: Data) async throws -> InstaBoxCatalog {
        let list = try await modelRequest(port: port, bearer: bearer, tier: nil)
        return try InstaBoxCatalog(health: health, list: list)
    }

    static func install(port: Int, bearer: String, tier: String) async throws {
        _ = try await modelRequest(port: port, bearer: bearer, tier: tier)
    }

    private static func modelRequest(port: Int, bearer: String, tier: String?) async throws -> Data? {
        let path = tier == nil ? "list" : "install"
        guard (1...65535).contains(port), let url = URL(string: "http://127.0.0.1:\(port)/models/\(path)") else {
            throw RuntimeError.message("Invalid tunnel port.")
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if !bearer.isEmpty { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let tier {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["tier": tier])
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 && tier == nil { return nil }
        if status == 404 { throw RuntimeError.message("Deploy the latest GPU server to install models.") }
        if status == 507 { throw RuntimeError.message("Insufficient disk space on the GPU machine.") }
        guard (200..<300).contains(status) else {
            throw RuntimeError.message("GPU model request failed (HTTP \(status)).")
        }
        return data
    }

    // Probe the loopback address without sending a request to an unrelated server.
    static func localPort(preferred: Int) throws -> Int {
        func probe(_ port: Int) throws -> Int {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EMFILE) }
            defer { Darwin.close(fd) }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            addr.sin_port = UInt16(port).bigEndian
            var length = socklen_t(addr.sin_len)
            try withUnsafeMutablePointer(to: &addr) { ptr in
                try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                    guard Darwin.bind(fd, socketAddress, length) == 0,
                          getsockname(fd, socketAddress, &length) == 0 else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                }
            }
            return Int(UInt16(bigEndian: addr.sin_port))
        }
        do { return try probe(preferred) }
        catch let error as POSIXError where error.code == .EADDRINUSE || error.code == .EACCES {
            return try probe(0)
        }
    }

    static func connect(machine: InstaBoxMachine, localPort: Int, remotePort: Int, apiKey: String) throws -> Process {
        guard let cli = findCLI() else {
            throw RuntimeError.message("Connecting a GPU tunnel needs the InstaBox CLI.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["port-forward", machine.displayName, "\(localPort):\(remotePort)"]
        var env = ProcessInfo.processInfo.environment
        if !apiKey.isEmpty { env["INSTABOX_API_KEY"] = apiKey }
        env["PATH"] = executablePath
        env["INSTABOX_QUIET"] = "1"
        process.environment = env
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }

    private static func mutate(_ machine: InstaBoxMachine, cli: String, apiSuffix: String, apiKey: String) async throws {
        if let path = findCLI() {
            _ = try await runCLI(path, arguments: [cli, machine.displayName], apiKey: apiKey, timeout: 180)
            return
        }
        guard !apiKey.isEmpty else { throw RuntimeError.message("Need the InstaBox CLI or an API key.") }
        _ = try await apiPOST(path: "machines/\(machine.id)/\(apiSuffix)", apiKey: apiKey, body: [:])
    }

    private static func which(_ name: String) -> String? {
        let envPath = executablePath
        for dir in envPath.split(separator: ":") {
            let candidate = String(dir) + "/" + name
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private static func runCLI(_ cli: String, arguments: [String], apiKey: String, timeout: TimeInterval = 20,
                               loginPrompt: (@MainActor @Sendable (String) -> Void)? = nil) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: cli)
                process.arguments = arguments
                var env = ProcessInfo.processInfo.environment
                if !apiKey.isEmpty { env["INSTABOX_API_KEY"] = apiKey }
                env["PATH"] = executablePath
                env["INSTABOX_QUIET"] = "1"
                process.environment = env
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                let deadline = DispatchTime.now() + timeout
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline) {
                    if process.isRunning { process.terminate() }
                }
                // Drain both pipes concurrently so a verbose transfer cannot block on stderr.
                let stderr = Task.detached {
                    let handle = err.fileHandleForReading
                    guard let loginPrompt else { return handle.readDataToEndOfFile() }
                    var output = Data()
                    while true {
                        let bytes = handle.availableData
                        if bytes.isEmpty { break }
                        output.append(bytes)
                        let prompt = String(decoding: output.suffix(2048), as: UTF8.self)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !prompt.isEmpty { await loginPrompt(prompt) }
                    }
                    return output
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let status = process.terminationStatus
                Task {
                    let errors = await stderr.value
                    if status == 0 {
                        continuation.resume(returning: data)
                    } else if status == 124 && arguments.prefix(2).elementsEqual(["jobs", "wait"]) {
                        continuation.resume(throwing: RuntimeError.jobRunning)
                    } else if status == 3 || loginPrompt != nil {
                        continuation.resume(throwing: RuntimeError.message("InstaBox sign-in incomplete. Sign in again or paste an API key."))
                    } else {
                        let message = String(decoding: errors, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: RuntimeError.message(message.isEmpty ? "InstaBox CLI failed." : message))
                    }
                }
            }
        }
    }

    private static func apiGET(path: String, apiKey: String) async throws -> Data {
        var request = URLRequest(url: apiRoot.appendingPathComponent(path))
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try throwIfNeeded(data: data, response: response)
        return data
    }

    private static func apiPOST(path: String, apiKey: String, body: [String: Any]) async throws -> Data {
        var request = URLRequest(url: apiRoot.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        try throwIfNeeded(data: data, response: response)
        return data
    }

    private static func throwIfNeeded(data: Data, response: URLResponse) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let detail = String(data: data, encoding: .utf8) ?? ""
            throw RuntimeError.message(detail.isEmpty ? "InstaBox API failed (HTTP \(status))." : detail)
        }
    }

    enum RuntimeError: LocalizedError {
        case message(String)
        case jobRunning
        var errorDescription: String? {
            switch self {
            case .message(let text): return text
            case .jobRunning: return "Installation in progress."
            }
        }
    }
}
