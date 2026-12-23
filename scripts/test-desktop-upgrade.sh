#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/Check.swift" <<'SWIFT'
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@main enum Check {
    static func main() throws {
        let frame = CGRect(x: 10, y: 10, width: 80, height: 30)
        let report = Label("Project Report", frame, actionRole: "AXButton")
        let far = Label("Project Report", frame.offsetBy(dx: 100, dy: 0), actionRole: "AXButton")
        precondition(SpeechTargetRecovery.candidate("Click Projct Report", labels: [report]) == report)
        precondition(SpeechTargetRecovery.candidate("Click Projct Report", labels: [report, far]) == nil)
        precondition(SpeechTargetRecovery.candidate("Click Project Report", labels: [report]) == nil)
        precondition(SpeechTargetRecovery.candidate("Type Projct Report", labels: [report]) == nil)
        precondition(SpeechTargetRecovery.candidate("Click Delet", labels: [Label("Delete", frame, actionRole: "AXButton")]) == nil)
        precondition(SpeechTargetRecovery.candidate("Click Version 12", labels: [Label("Version 13", frame, actionRole: "AXButton")]) == nil)
        precondition(DisplayCommand.parse("switch to second monitor")?.number == 2)
        precondition(DisplayCommand.parse("click Project Report on display 2")?.command == "click Project Report")
        precondition(DisplayCommand.parse("切换到第二个屏幕")?.number == 2)
        precondition(DisplayCommand.parse("type switch to second monitor") == nil)
        let planner = try Planner(model: "Qwen/Qwen3-VL-8B-Instruct", api: .chat, endpoint: "https://example.com/v1/chat/completions")
        let request = try planner.qwenVisionRequest(instruction: Planner.qwenVisionInstruction, input: "fixture", jpeg: Data([0xff,0xd8,0xff,0xd9]))
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String:Any]
        let messages = body["messages"] as! [[String:Any]]
        let content = messages[1]["content"] as! [[String:Any]]
        precondition((content[1]["image_url"] as! [String:String])["url"]!.hasPrefix("data:image/jpeg;base64,"))
        precondition(body["temperature"] as? Double == 0)
        let context = Planner.DesktopAgentContext(goal: "switch", frontmostApp: "Safari",
            openWindows: [.init(app:"Safari",title:"Fixture",isFrontmost:true,windowId:123,display:2)],
            installedApps: [], controls: [], history: [])
        let encoded = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
        precondition(encoded.contains("\"windowId\":123") && encoded.contains("\"display\":2"))
        print("PASS: 6 voice correction checks, 4 display commands, Qwen multimodal request and monitor metadata")
    }
}
SWIFT
swiftc -O -module-name DiveCore Sources/DiveCore/*.swift "$tmp/Check.swift" -o "$tmp/check"
"$tmp/check"
