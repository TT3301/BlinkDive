import Foundation
import XCTest
@testable import DiveCore

final class LocalRoutineTests: XCTestCase {
    private let sample = "Click Settings then click Dark then verify Dark mode enabled"

    func testSavedRoutineIsARecipeNotAnApproval() throws {
        let suite = "BlinkDive.RoutineTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LocalRoutineStore(defaults: defaults)
        try store.save(name: "Dark layout", command: sample, appID: "example.browser")
        let reopened = LocalRoutineStore(defaults: defaults)
        XCTAssertEqual(try reopened.command(named: "dark layout", in: "example.browser"), sample)
        XCTAssertThrowsError(try reopened.command(named: "Dark layout", in: "example.other"))
        XCTAssertThrowsError(try reopened.save(name: "DARK LAYOUT", command: sample, appID: "example.browser"))
        XCTAssertEqual(try reopened.list().count, 1)
        try reopened.forget("dark layout")
        XCTAssertTrue(try store.list().isEmpty)
    }

    func testSilentOrAmbiguousCommandsMayNotBeSaved() throws {
        let suite = "BlinkDive.RoutineTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LocalRoutineStore(defaults: defaults)
        for bad in ["Click Settings then click Dark", "Click Settings then type a password then verify Saved",
                    "Click Settings then click Settings then verify Enabled",
                    "Click Settings\nClick Export then verify Done"] {
            XCTAssertThrowsError(try store.save(name: "Daily", command: bad, appID: "example.browser"))
        }
        XCTAssertEqual(try store.list().count, 0)
    }

    func testReservedPrefixCannotBecomeAnotherAction() {
        XCTAssertEqual(LocalRoutineCommand.parse("Save routine Daily setup: " + sample),
                       .save(name: "Daily setup", command: sample))
        XCTAssertEqual(LocalRoutineCommand.parse("Run routine Daily setup"), .run("Daily setup"))
        XCTAssertEqual(LocalRoutineCommand.parse("Forget routine Daily setup"), .forget("Daily setup"))
        for malformed in ["Run routine", "Run routine More \"stuff\"", "Save routine", "Save routine a+b: x"] {
            XCTAssertEqual(LocalRoutineCommand.parse(malformed), .invalid)
        }
        XCTAssertNil(LocalRoutineCommand.parse("Ask how to run routine"))
    }
}
