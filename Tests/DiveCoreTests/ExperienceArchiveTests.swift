import Foundation
import XCTest
@testable import DiveCore
final class ExperienceArchiveTests: XCTestCase {
    func testPortableArchiveRoundTripAndRejection() async throws {
        try await MainActor.run {
        let a = "experience-test-"+UUID().uuidString
        let b = "experience-test-"+UUID().uuidString
        let d1=UserDefaults(suiteName:a)!, d2=UserDefaults(suiteName:b)!
        defer { d1.removePersistentDomain(forName:a);d2.removePersistentDomain(forName:b) }
        let first=DesktopExperience(defaults:d1)
        let second=DesktopExperience(defaults:d2)
        let candidates=[DesktopExperience.Candidate(id:1,text:"Blue choice",role:"AXRadioButton",checked:false),
                        DesktopExperience.Candidate(id:2,text:"Green choice",role:"AXRadioButton",checked:false)]
        let goal="Choose blue choice"
        let o=first.observe(goal:goal,app:"Synthetic",scene:"scene",candidates:candidates)!
        first.record(o,id:1,outcome:.verified)
        let archive=try first.exportArchive()
        let count=try second.inspectArchive(archive);precondition(count==1)
        precondition(!String(decoding:archive,as:UTF8.self).contains("Blue choice"))
        try second.importArchive(archive)
        let imported=second.observe(goal:goal,app:"Synthetic",scene:"scene",candidates:candidates)!
        precondition(second.priorities(imported)[1]==2)
        var envelope=try JSONSerialization.jsonObject(with:archive) as! [String:Any]
        envelope["sha256"]=String(repeating:"0",count:64)
        let damaged=try JSONSerialization.data(withJSONObject:envelope)
        do { try second.importArchive(damaged); fatalError("corrupt accepted") } catch {}
        precondition(second.priorities(imported)[1]==2)
        envelope=try JSONSerialization.jsonObject(with:archive) as! [String:Any];envelope["platform"]="Windows"
        do { try second.importArchive(JSONSerialization.data(withJSONObject:envelope));fatalError("wrong platform accepted") } catch {}
        second.clear()
        precondition(second.priorities(imported).isEmpty)
        second.record(imported,id:1,outcome:.verified)
        let empty=try second.inspectArchive(second.exportArchive());precondition(empty==0)
        print("PASS experience archive roundtrip, private fingerprints, checksum, platform, rejected import preserves state, generation invalidation")
        }
    }
    func testTransferFromArchiveToHeldOutLayoutAndCounterEvidence() async throws {
        try await MainActor.run {
            let a = "bd-test-" + UUID().uuidString, b = "bd-test-" + UUID().uuidString
            let da = UserDefaults(suiteName:a)!, db = UserDefaults(suiteName:b)!
            defer { da.removePersistentDomain(forName:a); db.removePersistentDomain(forName:b) }
            let trained = DesktopExperience(defaults:da), fresh = DesktopExperience(defaults:db)
            let goal = "Open reports then verify Ready"
            func layout(_ id: Int, _ other: String) -> [DesktopExperience.Candidate] {
                [.init(id:id,text:"Reports",role:"AXButton",checked:false),
                 .init(id:id+1,text:other,role:"AXButton",checked:false)]
            }
            let first = trained.observe(goal:goal,app:"fixture",candidates:layout(1,"First"))
            trained.record(first,id:1,outcome:.verified)
            let second = trained.observe(goal:goal,app:"fixture",candidates:layout(11,"Second"))
            trained.record(second,id:11,outcome:.verified)
            let cold = fresh.observe(goal:goal,app:"fixture",candidates:layout(41,"Unseen"))
            XCTAssertTrue(fresh.priorities(cold).isEmpty)
            try fresh.importArchive(trained.exportArchive())
            XCTAssertTrue(fresh.priorities(cold).isEmpty)
            let unseen=fresh.observe(goal:goal,app:"fixture",candidates:layout(41,"Unseen"))
            XCTAssertEqual(fresh.priorities(unseen)[41],1)
            fresh.record(unseen,id:41,outcome:.unchanged)
            fresh.record(unseen,id:41,outcome:.unchanged)
            XCTAssertTrue(fresh.priorities(fresh.observe(goal:goal,app:"fixture",candidates:layout(51,"Fourth"))).isEmpty)
            fresh.record(unseen,id:41,outcome:.verified)
            XCTAssertEqual(fresh.priorities(fresh.observe(goal:goal,app:"fixture",candidates:layout(51,"Fourth")))[51],1)
        }
    }
}
