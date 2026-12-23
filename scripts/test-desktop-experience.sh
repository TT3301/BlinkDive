#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/Check.swift" <<'SWIFT'
import Foundation
@main enum Check {
    @MainActor static func main() throws {
        let suite = "BlinkDiveExperienceTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DesktopExperience(defaults: defaults)
        func c(_ id: Int,_ label: String,_ role: String = "AXButton",_ checked: Bool? = nil) -> DesktopExperience.Candidate {
            .init(id: id,text: label,role: role,checked: checked)
        }
        let ob = store.observe(goal: "Open reports then verify Ready",app: "fixture",candidates: [c(1,"Reports"),c(2,"Other")])!
        precondition(store.hint(ob) == nil)
        store.record(ob,id: 1,outcome: .verified)
        let reopened = DesktopExperience(defaults: defaults)
        let fresh = reopened.observe(goal: "open reports then verify ready!",app: "fixture",candidates: [c(40,"Other"),c(17,"Reports")])!
        precondition(reopened.hint(fresh)?.contains("#17 was part of a previously verified task") == true)
        precondition(reopened.hint(reopened.observe(goal: "open reports then verify ready",app: "other",candidates: [c(40,"Other"),c(17,"Reports")])) == nil)
        precondition(reopened.hint(reopened.observe(goal: "open reports then verify ready",app: "fixture",candidates: [c(40,"New"),c(17,"Reports")])) == nil)
        precondition(reopened.hint(reopened.observe(goal: "close reports",app: "fixture",candidates: [c(40,"Other"),c(17,"Reports")])) == nil)
        let raw = String(decoding: defaults.data(forKey:"BlinkDiveExperienceV1")!,as:UTF8.self)
        precondition(!raw.contains("Reports") && !raw.contains("Open reports"))
        let fail = reopened.observe(goal: "Open options",app:"fixture",candidates:[c(1,"Options")])!
        reopened.record(fail,id:1,outcome:.transition)
        precondition(reopened.hint(fail) == nil)
        reopened.record(fail,id:1,outcome:.transition)
        precondition(reopened.hint(fail)?.contains("outcome unverified") == true)
        reopened.record(fail,id:1,outcome:.unchanged)
        reopened.record(fail,id:1,outcome:.unchanged)
        precondition(reopened.hint(fail)?.contains("reconsider") == true)
        let unsafe = reopened.observe(goal:"Open reports",app:"fixture",candidates:[c(1,"Reports"),c(2,"Reports"),c(3,"Delete"),c(4,"Read","OCR"),c(5,"Selected","AXButton",true),c(6,"Options")])!
        for id in 1...5 { precondition(unsafe.identity(for:id) == nil) }
        precondition(unsafe.identity(for:6) != nil)
        precondition(reopened.observe(goal:"Enter password",app:"fixture",candidates:[c(1,"Reports")]) == nil)
        let transfer = DesktopExperience(defaults: defaults, key: "TransferTest")
        let a = transfer.observe(goal:"Open Reports",app:"fixture",scene:"first",candidates:[c(1,"Reports"),c(2,"A")])!
        let repeatLayout = transfer.observe(goal:"Open Reports",app:"fixture",scene:"different title",candidates:[c(7,"Reports"),c(3,"A")])!
        let b = transfer.observe(goal:"Open Reports",app:"fixture",candidates:[c(10,"Reports"),c(11,"B")])!
        let unseen = transfer.observe(goal:"Open Reports",app:"fixture",candidates:[c(90,"Reports"),c(91,"C")])!
        transfer.record(a,id:1,outcome:.verified)
        transfer.record(repeatLayout,id:7,outcome:.verified)
        precondition(transfer.priorities(unseen).isEmpty)
        transfer.record(b,id:10,outcome:.verified)
        precondition(transfer.priorities(unseen)[90] == 1)
        precondition(transfer.hint(unseen)?.contains("multiple different layouts") == true)
        let control = DesktopExperience(defaults: defaults, key: "NoLearningControl")
        precondition(control.priorities(control.observe(goal:"Open Reports",app:"fixture",candidates:[c(90,"Reports"),c(91,"C")])).isEmpty)
        transfer.record(unseen,id:90,outcome:.unchanged); transfer.record(unseen,id:90,outcome:.unchanged)
        let fourth = transfer.observe(goal:"Open Reports",app:"fixture",candidates:[c(50,"Reports"),c(51,"D")])!
        precondition(transfer.priorities(fourth).isEmpty && transfer.priorities(unseen)[90] == -1)
        precondition(transfer.hint(fourth)?.contains("conflicting") == true)
        transfer.record(unseen,id:90,outcome:.verified)
        precondition(transfer.priorities(fourth)[50] == 1)
        reopened.clear()
        reopened.record(unsafe,id:6,outcome:.verified)
        precondition(reopened.hint(unsafe) == nil && defaults.data(forKey:"BlinkDiveExperienceV1") == nil)
        reopened.enabled = false
        precondition(reopened.observe(goal:"Open reports",app:"fixture",candidates:[c(1,"Reports")]) == nil)
        reopened.enabled = true
        precondition(reopened.hint(reopened.observe(goal:"Open reports",app:"fixture",candidates:[c(1,"Reports")])) == nil)
        precondition(DesktopExperience.finalEvidence("Open reports then verify Ready") == "Ready")
        precondition(DesktopExperience.finalEvidence("Open reports") == nil)
        precondition(DesktopExperience.finalEvidence("Scroll until the bottom") == nil)
        precondition(DesktopExperience.finalEvidence("打开报告然后验证“已就绪”") == "已就绪")
        print("PASS: verified route persistence and live-ID remapping, app/goal/layout isolation, weak transitions vs failures, sensitive/duplicate filtering, reset and disable, evidence extraction, independent-layout transfer, cold-start control, counterexample withdrawal and repair")
    }
}
SWIFT
swiftc -O -module-name DiveCore Sources/DiveCore/*.swift "$tmp/Check.swift" -o "$tmp/check"
"$tmp/check"
