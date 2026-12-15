import Foundation

/// Codex owns the browser sign-in and credentials. Only the completion text
/// and usage counts enter the planner.
public struct CodexCLI: Sendable {
    public static let defaultModel = "Codex default"
    private let executable: URL
    private let path: String

    public init() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
            + ["/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin",
               "/Applications/Codex.app/Contents/Resources", home + "/Applications/Codex.app/Contents/Resources"]
        guard let folder = folders.first(where: { FileManager.default.isExecutableFile(atPath: $0 + "/codex") })
        else { throw Failure.missing }
        self.init(executable: URL(fileURLWithPath: folder + "/codex"), path: folders.joined(separator: ":"))
    }

    init(executable: URL, path: String) {
        self.executable = executable
        self.path = path
    }

    private enum Failure: LocalizedError {
        case missing, failed, timeout
        var errorDescription: String? {
            switch self {
            case .missing: return "Install Codex CLI and reopen BlinkDive."
            case .failed: return "Check your Codex login, model access and CLI version."
            case .timeout: return "Codex timed out. Try again."
            }
        }
    }

    public func connect(signingIn: @MainActor () -> Void) async throws -> [String] {
        do {
            _ = try await run(["login", "status"])
        } catch Failure.failed {
            try Task.checkCancellation()
            await signingIn()
            _ = try await run(["login"], timeout: 180)
            _ = try await run(["login", "status"])
        }
        struct Catalog: Decodable {
            struct Model: Decodable { let visibility: String; let slug: String }
            let models: [Model]
        }
        let data = try? await run(["debug", "models", "--bundled"])
        try Task.checkCancellation()
        let catalog = data.flatMap { try? JSONDecoder().decode(Catalog.self, from: $0) }
        return [Self.defaultModel] + (catalog?.models.filter { $0.visibility == "list" }.map(\.slug) ?? [])
    }

    public func register(app: URL) async throws {
        _ = try await run(["mcp", "add", "blinkdive", "--", app.path, "--mcp"])
    }

    func complete(model: String, instruction: String, input: String) async throws -> Data {
        var args = ["exec", "--json", "--ephemeral", "--ignore-user-config", "--ignore-rules",
                    "--skip-git-repo-check", "--sandbox", "read-only", "--enable", "skip_host_skill_discovery",
                    "-c", "web_search=\"disabled\"", "-c", "approval_policy=\"never\"",
                    "-c", "project_doc_max_bytes=0", "-c", "memories.use_memories=false"]
        for feature in ["shell_tool", "unified_exec", "apps", "plugins", "multi_agent",
                        "browser_use", "computer_use", "view_image", "image_generation", "hooks"] {
            args += ["--disable", feature]
        }
        if model != Self.defaultModel { args += ["--model", model] }
        args.append("-")
        let prompt = "Reply with JSON only. Do not use tools or read files.\n\(instruction)\n\(input)"
        return try Self.reply(await run(args, input: Data(prompt.utf8), timeout: 75))
    }

    static func reply(_ output: Data) throws -> Data {
        typealias Object = [String: Any]
        var answer: String?
        for line in output.split(separator: 10) {
            guard let event = try JSONSerialization.jsonObject(with: Data(line)) as? Object else {
                throw WorkflowError.invalid
            }
            switch event["type"] as? String {
            case "item.completed":
                guard let item = event["item"] as? Object else { throw WorkflowError.invalid }
                if item["type"] as? String == "reasoning" { continue }
                guard item["type"] as? String == "agent_message" else { throw WorkflowError.invalid }
                answer = item["text"] as? String
            case "turn.failed", "error": throw Failure.failed
            case "turn.completed":
                guard let answer, answer.utf8.count <= 16384,
                      var result = try JSONSerialization.jsonObject(with: Data(answer.utf8)) as? Object,
                      result["usage"] == nil else { throw WorkflowError.invalid }
                if let counts = event["usage"] as? Object {
                    var usage = Object()
                    usage["prompt_tokens"] = counts["input_tokens"]
                    usage["completion_tokens"] = counts["output_tokens"]
                    if let cached = counts["cached_input_tokens"] {
                        usage["prompt_tokens_details"] = ["cached_tokens": cached]
                    }
                    result["usage"] = usage
                }
                return try JSONSerialization.data(withJSONObject: result)
            default: break
            }
        }
        throw WorkflowError.invalid
    }

    private func run(_ arguments: [String], input: Data? = nil, timeout: Int = 15) async throws -> Data {
        try Task.checkCancellation()
        let process = Process()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        process.currentDirectoryURL = directory
        process.executableURL = executable
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = path
        for key in ["OPENAI_API_KEY", "CODEX_API_KEY", "BLINKDIVE_API_KEY"] { environment[key] = nil }
        process.environment = environment
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = DispatchTime.now() + .seconds(timeout)
        let timeoutWork = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: deadline, execute: timeoutWork)
        defer { timeoutWork.cancel() }
        return try await withTaskCancellationHandler {
            let output = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                DispatchQueue.global().async {
                    do {
                        if let input { try stdin.fileHandleForWriting.write(contentsOf: input) }
                        try stdin.fileHandleForWriting.close()
                        let data = try stdout.fileHandleForReading.readToEnd() ?? Data()
                        process.waitUntilExit()
                        continuation.resume(returning: data)
                    } catch {
                        if process.isRunning { process.terminate() }
                        continuation.resume(throwing: error)
                    }
                }
            }
            try Task.checkCancellation()
            if DispatchTime.now() >= deadline { throw Failure.timeout }
            guard process.terminationStatus == 0 else { throw Failure.failed }
            return output
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}
