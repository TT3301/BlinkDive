import XCTest
@testable import DiveCore

final class RollbackPhraseTests: XCTestCase {
    func testChineseRollbackPhrases() {
        XCTAssertTrue(RollbackPhrase.matches("错了错了"))
        XCTAssertTrue(RollbackPhrase.matches("算了算了"))
        XCTAssertTrue(RollbackPhrase.matches("不要点"))
        XCTAssertTrue(RollbackPhrase.matches("撤回上一步"))
        XCTAssertTrue(RollbackPhrase.matches("回退"))
    }

    func testEnglishRollbackPhrases() {
        XCTAssertTrue(RollbackPhrase.matches("undo"))
        XCTAssertTrue(RollbackPhrase.matches("don't click"))
        XCTAssertTrue(RollbackPhrase.matches("never mind"))
        XCTAssertTrue(RollbackPhrase.matches("wrong wrong"))
    }

    func testCorrectionWithANewTargetIsNotRollback() {
        XCTAssertFalse(RollbackPhrase.matches("不对，点打印"))
        XCTAssertFalse(RollbackPhrase.matches("不要点红色，点蓝色"))
        XCTAssertFalse(RollbackPhrase.matches("click save"))
        XCTAssertFalse(RollbackPhrase.matches("打开chrome"))
    }

    func testJournalPopsLastAction() {
        var journal = ActionJournal()
        journal.record(.click("256GB"))
        journal.record(.click("Blue"))
        XCTAssertEqual(journal.pop(), .click("Blue"))
        XCTAssertEqual(journal.last, .click("256GB"))
    }
}
