import AppKit
import DiveCore
import SwiftUI

/// A private stdio server for one MCP client. No menu item or global
/// shortcut is installed in this process.
@MainActor
final class CodexTools {
    private typealias Object = [String: Any]
    private let guideURI = "blinkdive://commands"
    private let guide = "Use desktop_action with one command. Click Settings, Scroll down, Scroll up or Type hello. For a sequence, use Click Settings then click Dark then verify Dark mode enabled. Use exact labels in one window. Never send secrets. Review locally and check the window before retrying."
    private var review: CodexReview?
    private var pendingID: AnyHashable?

    func start() {
        signal(SIGPIPE, SIG_IGN)
        DispatchQueue.global().async {
            while let line = readLine() {
                DispatchQueue.main.sync { self.receive(Data(line.utf8)) }
            }
            DispatchQueue.main.async {
                self.review?.cancel()
                NSApp.terminate(nil)
            }
        }
    }

    private func write(_ body: Object) {
        guard var data = try? JSONSerialization.data(withJSONObject: body) else { return }
        data.append(10)
        do {
            try FileHandle.standardOutput.write(contentsOf: data)
        } catch {
            review?.cancel()
            NSApp.terminate(nil)
        }
    }

    private func reply(_ id: Any, _ result: Object) {
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func error(_ id: Any, _ code: Int, _ message: String) {
        write(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private func result(_ id: Any, _ text: String, failed: Bool) {
        reply(id, ["content": [["type": "text", "text": text]], "isError": failed])
    }

    private func requestID(_ value: Any?) -> AnyHashable? {
        if let string = value as? String { return string }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number as? Int
    }

    private func receive(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else {
            error(NSNull(), -32700, "Parse error")
            return
        }
        guard let message = json as? Object, message["jsonrpc"] as? String == "2.0",
              let method = message["method"] as? String else {
            error(NSNull(), -32600, "Invalid request")
            return
        }
        let params = message["params"] as? Object ?? [:]
        guard let id = message["id"] else {
            if method == "notifications/cancelled", let pendingID,
               requestID(params["requestId"]) == pendingID { review?.cancel() }
            return
        }
        guard let validID = requestID(id) else {
            error(NSNull(), -32600, "Invalid request ID")
            return
        }
        if message["params"] != nil && !(message["params"] is Object) {
            error(id, -32602, "Expected an object for params")
            return
        }
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? ""
            let supported = ["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]
            reply(id, ["protocolVersion": supported.contains(version) ? version : "2025-11-25",
                       "capabilities": ["tools": Object(), "resources": Object()],
                       "serverInfo": ["name": "blinkdive", "version": "1.0.0"]])
        case "ping": reply(id, [:])
        case "resources/list":
            reply(id, ["resources": [["uri": guideURI, "name": "BlinkDive commands", "mimeType": "text/plain"]]])
        case "resources/templates/list":
            reply(id, ["resourceTemplates": [Object]()])
        case "resources/read":
            guard let uri = params["uri"] as? String else {
                error(id, -32602, "Expected a resource URI")
                return
            }
            guard uri == guideURI else { error(id, -32002, "Resource not found"); return }
            reply(id, ["contents": [["uri": uri, "mimeType": "text/plain", "text": guide]]])
        case "tools/list":
            let schema: Object = [
                "type": "object", "additionalProperties": false, "required": ["command"],
                "properties": ["command": [
                    "type": "string", "maxLength": 500,
                    "description": "Click Settings, Click Settings then click Dark then verify Dark mode enabled, Scroll down, Scroll up, or Type hello. Use exact visible labels."
                ] as Object]
            ]
            let tool: Object = [
                "name": "desktop_action", "inputSchema": schema,
                "description": "Use BlinkDive for a user-requested click, scroll or text entry in a desktop window. The user chooses the window and confirms locally. Never send secrets. Check the result before retrying."
            ]
            reply(id, ["tools": [tool]])
        case "tools/call":
            guard params["name"] as? String == "desktop_action",
                  let args = params["arguments"] as? Object, args.count == 1,
                  let command = args["command"] as? String, (1...500).contains(command.utf16.count),
                  command.rangeOfCharacter(from: .controlCharacters) == nil else {
                error(id, -32602, "Expected desktop_action with a single command")
                return
            }
            guard review == nil else { result(id, "Another action is pending.", failed: true); return }
            switch Intent.parse(command) {
            case .click, .scrollUp, .scrollDown, .type, .sequence: break
            default: result(id, "Use Click, Scroll or Type.", failed: true); return
            }
            pendingID = validID
            let controller = CodexReview()
            review = controller
            controller.present(command) { [weak self] text, failed in
                self?.review = nil
                self?.pendingID = nil
                self?.result(id, text, failed: failed)
            }
        default: error(id, -32601, "Method not found")
        }
    }
}
