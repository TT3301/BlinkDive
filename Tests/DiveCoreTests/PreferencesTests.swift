import XCTest
@testable import DiveCore

final class PreferencesTests: XCTestCase {
    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "com.byte271.blinkdive.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    func testDefaultsAndRoundTripPersistence() {
        let defaults = makeIsolatedDefaults()
        let store = AppPreferencesStore(defaults: defaults)

        XCTAssertEqual(store.appearance, .system)
        XCTAssertEqual(store.menuBarIcon, .bird)
        XCTAssertTrue(store.repliesEnabled)

        store.appearance = .dark
        store.menuBarIcon = .monochrome
        store.repliesEnabled = false

        let reloaded = AppPreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.appearance, .dark)
        XCTAssertEqual(reloaded.menuBarIcon, .monochrome)
        XCTAssertFalse(reloaded.repliesEnabled)

        reloaded.appearance = .light
        reloaded.menuBarIcon = .scope
        reloaded.repliesEnabled = true

        XCTAssertEqual(store.appearance, .light)
        XCTAssertEqual(store.menuBarIcon, .scope)
        XCTAssertTrue(store.repliesEnabled)
    }

    func testInvalidStoredValuesFallBackSafely() {
        let defaults = makeIsolatedDefaults()
        defaults.set("neon", forKey: AppPreferencesStore.appearanceKey)
        defaults.set("unknown-icon", forKey: AppPreferencesStore.menuBarIconKey)

        let store = AppPreferencesStore(defaults: defaults)
        XCTAssertEqual(store.appearance, .system)
        XCTAssertEqual(store.menuBarIcon, .bird)
    }
}
