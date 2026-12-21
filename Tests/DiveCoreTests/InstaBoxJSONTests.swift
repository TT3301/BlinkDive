import XCTest
@testable import DiveCore

final class InstaBoxJSONTests: XCTestCase {
    func testParsesMachineArray() throws {
        let json = """
        [{"id":"m_1","name":"gpu-box","state":"running","vcpus":8,"gpu":"rtx5090"}]
        """.data(using: .utf8)!
        let machines = InstaBoxJSON.machines(from: json)
        XCTAssertEqual(machines.count, 1)
        XCTAssertEqual(machines[0].name, "gpu-box")
        XCTAssertTrue(machines[0].isRunning)
        XCTAssertEqual(machines[0].gpu, "rtx5090")
    }

    func testParsesWrappedMachines() throws {
        let json = """
        {"machines":[{"id":"m_2","name":"idle","state":"stopped"}]}
        """.data(using: .utf8)!
        let machines = InstaBoxJSON.machines(from: json)
        XCTAssertEqual(machines.first?.displayName, "idle")
        XCTAssertFalse(machines.first?.isRunning ?? true)
    }
}
