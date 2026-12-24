import AppKit
import DiveCore
import SwiftUI

/// A private stdio server exposing 7 verified desktop MCP tools.
/// Supports one-time session authorization so AI clients can observe, launch,
/// switch, act, and verify multi-step workflows without per-step focus-stealing popups.
@MainActor
final class CodexTools {
    private typealias Object = [String: Any]
    private let guideURI = "blinkdive://commands"
    private let guide = """
    BlinkDive MCP tools:
    1. session_manage(action: start|status|end, scope: window|desktop, ttlMinutes, reason, windowId) — ask the user ONCE to authorize continuous control.
    2. list_windows() — enumerate external visible windows (BlinkDive excluded).
    3. select_window(windowId) — bring a target window to front and pin it.
    4. launch_app(app, url?) — open or switch apps (Safari, Chrome, Notes, Finder, Terminal, Chinese aliases) or validated https URLs.
    5. observe_window(windowId?, includeImage?, annotated?) — read AX/OCR labels with #1..#N IDs and optional Set-of-Mark PNG screenshot.
    6. desktop_action(command, windowId?) — run Click #N, Click <label>, Scroll up/down, Type <text>, Press <key/shortcut>, or Open <app/url>. Verified via before/after frame diff when a session is active.
    7. action_status(historyLimit?) — inspect session state and recent action verification records.
    8. undo_last(windowId?) — undo the previous desktop step. Use this when the user says the last action was wrong.
    """
    private let controlSession = ControlSession()
    private let grantPanel = SessionGrantPanel()
    private var review: CodexReview?
    private var pendingID: AnyHashable?
    private var actionTask: Task<Void, Never>?
    private var lastActionCommand = ""
    private var lastActionWindow: UInt32?

    func start() {
        signal(SIGPIPE, SIG_IGN)
        DispatchQueue.global().async {
            while let line = readLine() {
                DispatchQueue.main.sync { self.receive(Data(line.utf8)) }
            }
            DispatchQueue.main.async {
                self.review?.cancel()
                self.grantPanel.cancel()
                self.controlSession.end()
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
            grantPanel.cancel()
            controlSession.end()
            NSApp.terminate(nil)
        }
    }

    private func reply(_ id: Any, _ result: Object) {
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func error(_ id: Any, _ code: Int, _ message: String) {
        write(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private func textResult(_ id: Any, _ text: String, failed: Bool = false) {
        reply(id, ["content": [["type": "text", "text": text]], "isError": failed])
    }

    private func jsonResult(_ id: Any, _ payload: Object, failed: Bool = false, imageBase64: String? = nil) {
        let jsonString: String
        if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            jsonString = str
        } else {
            jsonString = "{}"
        }
        var content: [Object] = [["type": "text", "text": jsonString]]
        if let imageBase64 {
            content.append(["type": "image", "data": imageBase64, "mimeType": "image/png"])
        }
        reply(id, ["content": content, "isError": failed])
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
               requestID(params["requestId"]) == pendingID {
                review?.cancel()
                grantPanel.cancel()
            }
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
            reply(id, [
                "protocolVersion": supported.contains(version) ? version : "2025-11-25",
                "capabilities": ["tools": Object(), "resources": Object()],
                "serverInfo": ["name": "blinkdive", "version": "1.0.0"]
            ])
        case "ping":
            reply(id, [:])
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
            reply(id, ["tools": toolDefinitions()])
        case "tools/call":
            guard let name = params["name"] as? String else {
                error(id, -32602, "Expected tool name")
                return
            }
            let args = params["arguments"] as? Object ?? [:]
            handleToolCall(id: id, validID: validID, name: name, args: args)
        default:
            error(id, -32601, "Method not found")
        }
    }

    private func toolDefinitions() -> [Object] {
        [
            [
                "name": "session_manage",
                "description": "Start (with one-time user consent popup), inspect, or end a continuous desktop control session.",
                "inputSchema": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["action"],
                    "properties": [
                        "action": ["type": "string", "enum": ["start", "status", "end"]],
                        "scope": ["type": "string", "enum": ["window", "desktop"]],
                        "ttlMinutes": ["type": "integer", "minimum": 1, "maximum": 60],
                        "windowId": ["type": "integer"],
                        "reason": ["type": "string", "maxLength": 240]
                    ] as Object
                ] as Object
            ],
            [
                "name": "list_windows",
                "description": "List visible external desktop windows with windowId, pid, app, title, bounds, and frontmost state (excludes BlinkDive).",
                "inputSchema": [
                    "type": "object",
                    "additionalProperties": false,
                    "properties": Object()
                ] as Object
            ],
            [
                "name": "select_window",
                "description": "Bring an external window to the foreground and pin it as the active target window.",
                "inputSchema": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["windowId"],
                    "properties": ["windowId": ["type": "integer"] as Object]
                ] as Object
            ],
            [
                "name": "launch_app",
                "description": "Launch or activate an exact installed application. Use open_url for a website; do not pass website names as app.",
                "inputSchema": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["app"],
                    "properties": [
                        "app": ["type": "string", "maxLength": 120],
                        "url": ["type": "string", "maxLength": 2048]
                    ] as Object
                ] as Object
            ],
            [
                "name": "open_url",
                "description": "Request navigation to a validated HTTP(S) address or exact known website without treating the site as an app. Address load is not independently verified.",
                "inputSchema": [
                    "type": "object", "additionalProperties": false,
                    "required": ["url"],
                    "properties": ["url": ["type": "string", "maxLength": 2048]]
                ] as Object
            ],
            [
                "name": "observe_window",
                "description": "Capture the target window with indexed AX/OCR elements (#1..#N) and optional Set-of-Mark annotated PNG screenshot.",
                "inputSchema": [
                    "type": "object",
                    "additionalProperties": false,
                    "properties": [
                        "windowId": ["type": "integer"],
                        "includeImage": ["type": "boolean"],
                        "annotated": ["type": "boolean"]
                    ] as Object
                ] as Object
            ],
            [
                "name": "desktop_action",
                "description": "Perform a desktop action (Click #N, Click Label, Scroll down/up, Type text, Press key/shortcut, Open app/url). Runs smoothly with frame-diff verification inside an authorized session; otherwise prompts local confirmation.",
                "inputSchema": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["command"],
                    "properties": [
                        "command": ["type": "string", "maxLength": 500],
                        "windowId": ["type": "integer"]
                    ] as Object
                ] as Object
            ],
            [
                "name": "undo_last",
                "description": "Undo the previous desktop step. Call this when the user says the last action was wrong, 错了, 不要点, 算了, undo, or never mind.",
                "inputSchema": [
                    "type": "object",
                    "additionalProperties": false,
                    "properties": [
                        "windowId": ["type": "integer"]
                    ] as Object
                ] as Object
            ],
            [
                "name": "action_status",
                "description": "Inspect the active control session status, remaining time, last action result, and recent verification history.",
                "inputSchema": [
                    "type": "object",
                    "additionalProperties": false,
                    "properties": [
                        "historyLimit": ["type": "integer", "minimum": 0, "maximum": 20]
                    ] as Object
                ] as Object
            ]
        ]
    }

    private func handleToolCall(id: Any, validID: AnyHashable, name: String, args: Object) {
        switch name {
        case "list_windows":
            let windows = Desktop.listExternalWindows().map { $0.toJSON() }
            jsonResult(id, ["count": windows.count, "windows": windows])

        case "undo_last":
            guard controlSession.isActive else {
                textResult(id, "Start a control session with session_manage before undo_last.", failed: true)
                return
            }
            let reqWid = (args["windowId"] as? Int).flatMap(UInt32.init(exactly:))
            if let reqWid, Desktop.resolveWindow(windowId: reqWid) == nil {
                textResult(id, "The requested undo window is no longer available.", failed: true)
                return
            }
            guard let target = controlSession.resolveTargetWindow(requestedWindowId: reqWid),
                  controlSession.allows(target) else {
                textResult(id, "Requested window is outside the authorized session.", failed: true)
                return
            }
            actionTask?.cancel()
            let pending = actionTask
            actionTask = Task { @MainActor in
                _ = await pending?.value
                do {
                    let live = try await Desktop.activateWindow(windowId: target.windowId)
                    if lastActionWindow == target.windowId,
                       case .scroll(let up, let amount) = Intent.parse(lastActionCommand) {
                        try await Desktop.perform(.scroll(up: !up, lines: amount.lines(in: live.window), paced: amount.paced), in: live.window)
                    } else {
                        try await Desktop.perform(.shortcut(.commandZ), in: live.window)
                    }
                    jsonResult(id, ["undone": true, "windowId": Int(target.windowId)])
                } catch {
                    textResult(id, error.localizedDescription, failed: true)
                }
            }

        case "action_status":
            let limit = (args["historyLimit"] as? Int) ?? 5
            jsonResult(id, controlSession.statusPayload(historyLimit: limit))

        case "session_manage":
            guard let action = args["action"] as? String else {
                error(id, -32602, "Expected action: start, status, or end")
                return
            }
            if action == "status" {
                jsonResult(id, controlSession.statusPayload())
                return
            }
            if action == "end" {
                controlSession.end()
                jsonResult(id, controlSession.statusPayload())
                return
            }
            guard action == "start" else {
                error(id, -32602, "Unknown session_manage action")
                return
            }
            let scope = (args["scope"] as? String) ?? "desktop"
            let ttl = max(1, min(60, (args["ttlMinutes"] as? Int) ?? 10))
            let reason = args["reason"] as? String
            let reqWid = (args["windowId"] as? Int).flatMap(UInt32.init(exactly:))
            let target = reqWid.flatMap { Desktop.resolveWindow(windowId: $0) }
                ?? Desktop.listExternalWindows().first(where: { $0.isFrontmost })
            if scope == "window" && target == nil {
                textResult(id, "No target window found for window-scoped session.", failed: true)
                return
            }
            if pendingID != nil {
                textResult(id, "Another authorization prompt is already pending.", failed: true)
                return
            }
            pendingID = validID
            grantPanel.prompt(scope: scope, target: target, ttlMinutes: ttl, reason: reason) { [weak self] allowed in
                guard let self else { return }
                self.pendingID = nil
                if allowed {
                    self.controlSession.start(scope: scope, target: target, ttlMinutes: ttl)
                    self.jsonResult(id, self.controlSession.statusPayload())
                } else {
                    self.textResult(id, "User denied the control session request.", failed: true)
                }
            }

        case "select_window":
            guard let wid = (args["windowId"] as? Int).flatMap(UInt32.init(exactly:)) else {
                error(id, -32602, "Expected valid uint32 windowId")
                return
            }
            guard controlSession.isActive, controlSession.scope == "desktop" else {
                textResult(id, "Start a desktop-scoped session via session_manage before switching windows.", failed: true)
                return
            }
            Task { @MainActor in
                do {
                    let info = try await Desktop.activateWindow(windowId: wid)
                    try controlSession.selectWindow(info)
                    jsonResult(id, ["ok": true, "window": info.toJSON()])
                } catch {
                    textResult(id, error.localizedDescription, failed: true)
                }
            }

        case "launch_app":
            guard let app = args["app"] as? String, !app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                error(id, -32602, "Expected non-empty app name")
                return
            }
            let url = args["url"] as? String
            if !controlSession.isActive || controlSession.scope != "desktop" {
                textResult(id, "Start a desktop-scoped session via session_manage before launching apps.", failed: true)
                return
            }
            Task { @MainActor in
                do {
                    let message = try await Desktop.launchApplication(named: app, url: url)
                    jsonResult(id, ["ok": true, "message": message])
                } catch {
                    textResult(id, error.localizedDescription, failed: true)
                }
            }

        case "open_url":
            guard let raw = args["url"] as? String, let url = DesktopAgent.normalizeURL(raw) else {
                error(id, -32602, "Expected a validated website address")
                return
            }
            guard controlSession.isActive, controlSession.scope == "desktop", !AppPreferencesStore().guideMode else {
                textResult(id, "Start a desktop-scoped session outside Guide mode before navigating.", failed: true)
                return
            }
            Task { @MainActor in
                do {
                    _ = try Desktop.openAddressDirect(url)
                    jsonResult(id, ["ok": true, "navigationRequested": true, "verifiedAddress": false, "url": url])
                } catch {
                    textResult(id, error.localizedDescription, failed: true)
                }
            }

        case "observe_window":
            guard controlSession.isActive else {
                textResult(id, "Start a control session via session_manage before observing windows.", failed: true)
                return
            }
            let reqWid = (args["windowId"] as? Int).flatMap(UInt32.init(exactly:))
            let includeImage = (args["includeImage"] as? Bool) ?? true
            let annotated = (args["annotated"] as? Bool) ?? true
            guard let target = controlSession.resolveTargetWindow(requestedWindowId: reqWid),
                  controlSession.allows(target) else {
                textResult(id, "No authorized window found to observe.", failed: true)
                return
            }
            Task { @MainActor in
                do {
                    let labels = (try? await Desktop.labels(in: target.window)) ?? []
                    controlSession.indexedLabels = Array(labels.prefix(80))
                    let elements: [Object] = controlSession.indexedLabels.enumerated().map { idx, label in
                        [
                            "id": idx + 1,
                            "text": label.text,
                            "role": label.semanticRole ?? label.actionRole ?? "text",
                            "bounds": [
                                "x": Int(label.rect.origin.x.rounded()),
                                "y": Int(label.rect.origin.y.rounded()),
                                "width": Int(label.rect.width.rounded()),
                                "height": Int(label.rect.height.rounded())
                            ]
                        ]
                    }
                    var imageBase64: String?
                    var imgW = 0
                    var imgH = 0
                    if includeImage {
                        let shot = try await Desktop.captureAnnotatedPNGBase64(
                            in: target.window,
                            labels: controlSession.indexedLabels,
                            annotated: annotated
                        )
                        imageBase64 = shot.base64
                        imgW = shot.width
                        imgH = shot.height
                    }
                    jsonResult(id, [
                        "window": target.toJSON(),
                        "elementCount": elements.count,
                        "elements": elements,
                        "imageWidth": imgW,
                        "imageHeight": imgH,
                        "annotated": annotated && includeImage
                    ], imageBase64: imageBase64)
                } catch {
                    textResult(id, error.localizedDescription, failed: true)
                }
            }

        case "desktop_action":
            guard let command = args["command"] as? String,
                  (1...500).contains(command.utf16.count),
                  command.rangeOfCharacter(from: .controlCharacters) == nil else {
                error(id, -32602, "Expected desktop_action with a valid command string")
                return
            }
            let reqWid = (args["windowId"] as? Int).flatMap(UInt32.init(exactly:))
            if controlSession.isActive {
                guard let target = controlSession.resolveTargetWindow(requestedWindowId: reqWid),
                      controlSession.allows(target) else {
                    textResult(id, "Requested window is outside the authorized session.", failed: true)
                    return
                }
                actionTask?.cancel()
                actionTask = Task { @MainActor in
                    await executeAuthorizedAction(id: id, command: command, target: target)
                    lastActionCommand = command
                    lastActionWindow = target.windowId
                }
                return
            }

            // Legacy manual-review path when no control session is active.
            guard review == nil else { textResult(id, "Another action is pending.", failed: true); return }
            switch Intent.parse(command) {
            case .click, .scroll, .repeatScroll, .type, .sequence: break
            default: textResult(id, "Use Click, Scroll or Type, or start a control session with session_manage.", failed: true); return
            }
            pendingID = validID
            let controller = CodexReview()
            review = controller
            controller.present(command) { [weak self] text, failed in
                self?.review = nil
                self?.pendingID = nil
                self?.textResult(id, text, failed: failed)
            }

        default:
            error(id, -32601, "Unknown tool: \(name)")
        }
    }

    private func executeAuthorizedAction(id: Any, command: String, target: Desktop.WindowInfo) async {
        let start = ProcessInfo.processInfo.systemUptime
        let actionID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)).lowercased()
        let iso = ISO8601DateFormatter()
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            let liveTarget = try await Desktop.activateWindow(windowId: target.windowId)
            let beforeFrame = try? await Desktop.captureFrame(in: liveTarget.window)
            let message: String

            // Direct Set-of-Mark #N element click support
            if let range = trimmed.range(of: #"^(?:click|tap|点击|點擊)\s+#(\d+)$"#, options: [.regularExpression, .caseInsensitive]) {
                let digits = trimmed[range].split(separator: "#").last.map(String.init) ?? ""
                guard let idx = Int(digits), idx >= 1, idx <= controlSession.indexedLabels.count else {
                    throw NSError(domain: "BlinkDive", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: "Element #\(digits) is not in the latest observe_window snapshot."
                    ])
                }
                let label = controlSession.indexedLabels[idx - 1]
                try await Desktop.perform(.click(label), in: liveTarget.window)
                message = "Clicked #\(idx) (\(label.text))."
            } else {
                let parsed = Intent.parse(trimmed)
                switch parsed {
                case .click(let query):
                    let labels = try await Desktop.labels(in: liveTarget.window)
                    let match: DiveCore.Label
                    switch LabelIndex(labels).match(query, allowSubstring: true) {
                    case .found(let found):
                        match = found
                    case .ambiguous:
                        throw NSError(domain: "BlinkDive", code: 3, userInfo: [
                            NSLocalizedDescriptionKey: "Multiple visible targets match '\(query)'. Use observe_window and Click #N."
                        ])
                    case .missing:
                        throw NSError(domain: "BlinkDive", code: 3, userInfo: [
                            NSLocalizedDescriptionKey: "Could not find visible target '\(query)'."
                        ])
                    }
                    try await Desktop.perform(.click(match), in: liveTarget.window)
                    message = "Clicked “\(match.text)”."
                case .scroll(let up, let amount):
                    try await Desktop.perform(.scroll(up: up, lines: amount.lines(in: liveTarget.window), paced: amount.paced), in: liveTarget.window)
                    message = up ? "Scrolled up." : "Scrolled down."
                case .type(let text):
                    try await Desktop.perform(.type(text), in: liveTarget.window)
                    message = "Typed text."
                case .key(let key):
                    try await Desktop.perform(.key(key), in: liveTarget.window)
                    message = "Pressed \(key.title)."
                case .shortcut(let shortcut):
                    try await Desktop.perform(.shortcut(shortcut), in: liveTarget.window)
                    message = "Pressed \(shortcut.title)."
                case .openApplication(let appName):
                    guard controlSession.scope == "desktop" else {
                        throw NSError(domain: "BlinkDive", code: 4, userInfo: [
                            NSLocalizedDescriptionKey: "Current session is window-scoped; start a desktop session to launch apps."
                        ])
                    }
                    message = try await Desktop.launchApplication(named: appName)
                case .openAddress(let url):
                    guard controlSession.scope == "desktop" else {
                        throw NSError(domain: "BlinkDive", code: 4, userInfo: [
                            NSLocalizedDescriptionKey: "Current session is window-scoped; start a desktop session to open URLs."
                        ])
                    }
                    message = try await Desktop.launchApplication(named: "", url: url)
                default:
                    throw NSError(domain: "BlinkDive", code: 4, userInfo: [
                        NSLocalizedDescriptionKey: "Unsupported action in session mode: \(trimmed)"
                    ])
                }
            }

            try? await Task.sleep(nanoseconds: 220_000_000)
            let afterTarget = Desktop.resolveWindow(windowId: liveTarget.windowId) ?? liveTarget
            let afterFrame = try? await Desktop.captureFrame(in: afterTarget.window)
            let diff = Desktop.compareFrames(before: beforeFrame, after: afterFrame)
            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let record = ActionRecord(
                id: actionID,
                command: trimmed,
                ok: true,
                verified: diff.changed,
                screenChanged: diff.changed,
                pixelDiffPercent: diff.diffPercent,
                beforeHash: diff.beforeHash,
                afterHash: diff.afterHash,
                message: message,
                elapsedMs: elapsedMs,
                windowId: afterTarget.windowId,
                app: afterTarget.app,
                timestamp: iso.string(from: Date())
            )
            controlSession.record(record)
            jsonResult(id, record.toJSON())
        } catch {
            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let record = ActionRecord(
                id: actionID,
                command: trimmed,
                ok: false,
                verified: false,
                screenChanged: false,
                pixelDiffPercent: 0,
                beforeHash: "",
                afterHash: "",
                message: error.localizedDescription,
                elapsedMs: elapsedMs,
                windowId: target.windowId,
                app: target.app,
                timestamp: iso.string(from: Date())
            )
            controlSession.record(record)
            jsonResult(id, record.toJSON(), failed: true)
        }
    }
}
