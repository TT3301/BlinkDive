import XCTest
@testable import DiveCore

final class ShortcutConfigTests: XCTestCase {
    func testParsesAndSerializesDefaultsAndGlyphs() {
        let skydive = ShortcutBinding.parse("Ctrl + Space", source: "skydive")
        XCTAssertEqual(skydive, ShortcutBinding.skydiveDefault)
        XCTAssertEqual(skydive?.displaySymbols, "⌃ Space")

        let macGlyphs = ShortcutBinding.parse("⌃⌥Space", source: "mac")
        XCTAssertEqual(macGlyphs?.modifiers, ShortcutBinding.blinkDiveDefault.modifiers)
        XCTAssertEqual(macGlyphs?.key, ShortcutBinding.blinkDiveDefault.key)
        XCTAssertEqual(macGlyphs?.source, "mac")
        XCTAssertEqual(macGlyphs?.serialized, "Ctrl+Option+Space")

        let cmdK = ShortcutBinding.parse("CommandOrControl+K", source: "electron")
        XCTAssertEqual(cmdK?.serialized, "Command+K")
        XCTAssertEqual(cmdK?.keyCode, 40)
    }

    func testRejectsBareOrDangerousChords() {
        XCTAssertNil(ShortcutBinding.parse("Space"))
        XCTAssertNil(ShortcutBinding.parse("Ctrl+Escape"))
        XCTAssertNil(ShortcutBinding.parse("Command+Q"))
        XCTAssertNil(ShortcutBinding.parse("Command+W"))
        XCTAssertNil(ShortcutBinding.parse("Command+H"))
        XCTAssertNil(ShortcutBinding.parse("Command+M"))
    }

    func testImportsFromTOMLAndHandlesMissingFile() {
        let toml = """
        [skydive]
        toggle = "Ctrl+Space"
        """
        let found = ChatGPTShortcutImporter.extractFromTOML(toml)
        XCTAssertEqual(found?.serialized, "Ctrl+Space")

        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-chatgpt-\(UUID().uuidString).json")
        let res = ChatGPTShortcutImporter.importIfPermitted(overridePaths: [missingURL])
        XCTAssertFalse(res.found)
        XCTAssertNil(res.binding)
    }
}
