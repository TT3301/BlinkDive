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
        XCTAssertEqual(store.liveVoice, .blinkdive)
        XCTAssertFalse(store.geminiScreenVideo)
        XCTAssertFalse(store.guideMode)
        XCTAssertFalse(store.sawFirstRunHint)
        XCTAssertFalse(store.sawStartSetup)

        store.appearance = .dark
        store.menuBarIcon = .monochrome
        store.repliesEnabled = false
        store.liveVoice = .gemini
        store.geminiScreenVideo = true
        store.guideMode = true
        store.sawFirstRunHint = true
        store.sawStartSetup = true

        let reloaded = AppPreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.appearance, .dark)
        XCTAssertEqual(reloaded.menuBarIcon, .monochrome)
        XCTAssertFalse(reloaded.repliesEnabled)
        XCTAssertEqual(reloaded.liveVoice, .gemini)
        XCTAssertTrue(reloaded.geminiScreenVideo)
        XCTAssertTrue(reloaded.guideMode)
        XCTAssertTrue(reloaded.sawFirstRunHint)
        XCTAssertTrue(reloaded.sawStartSetup)

        reloaded.appearance = .light
        reloaded.menuBarIcon = .scope
        reloaded.repliesEnabled = true

        XCTAssertEqual(store.appearance, .light)
        XCTAssertEqual(store.menuBarIcon, .scope)
        XCTAssertTrue(store.repliesEnabled)
        XCTAssertTrue(store.guideMode)
        XCTAssertTrue(store.sawFirstRunHint)
    }

    func testStartSetupRequiresCompletionAndPersistedConfiguration() {
        let defaults = makeIsolatedDefaults()
        let store = AppPreferencesStore(defaults: defaults)
        XCTAssertTrue(store.requiresStartSetup)
        store.sawStartSetup = true
        XCTAssertTrue(store.requiresStartSetup)
        store.completedStartSetup = true
        XCTAssertTrue(store.requiresStartSetup)
        store.appLanguage = .english
        store.shortcutBinding = .blinkDiveDefault
        XCTAssertFalse(store.requiresStartSetup)
        defaults.removeObject(forKey: AppPreferencesStore.shortcutBindingKey)
        XCTAssertTrue(store.requiresStartSetup)
    }

    func testOnlyCompleteDirectCommandsCanSkipConfirmationAfterOptIn() {
        let defaults = makeIsolatedDefaults()
        let store = AppPreferencesStore(defaults: defaults)
        let click = Intent.click("Settings")
        XCTAssertTrue(store.canRunDirectly(click, complete: true, resolvedLocally: true))
        store.confirmBeforeRunning = true
        XCTAssertFalse(store.canRunDirectly(click, complete: true, resolvedLocally: true))
        store.confirmBeforeRunning = false
        let reloaded = AppPreferencesStore(defaults: defaults)
        XCTAssertTrue(reloaded.canRunDirectly(click, complete: true, resolvedLocally: true))
        reloaded.guideMode = true
        XCTAssertFalse(reloaded.canRunDirectly(click, complete: true, resolvedLocally: true))
        reloaded.guideMode = false
        XCTAssertFalse(reloaded.canRunDirectly(.click("Delete"), complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(.click("Send"), complete: true, resolvedLocally: true))
        XCTAssertTrue(AppPreferencesStore.holdsForReview("Click the Send button"))
        XCTAssertTrue(AppPreferencesStore.holdsForReview("Pay now"))
        XCTAssertFalse(reloaded.canRunDirectly(Intent.parse("Click Save then click Delete"),
                                               complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(click, complete: false, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(.task("Enable dark mode"), complete: true, resolvedLocally: true))
        let focus = Intent.parse("Focus the search field")
        XCTAssertTrue(reloaded.canRunDirectly(focus, complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(focus, complete: true, resolvedLocally: false))
        XCTAssertFalse(reloaded.canRunDirectly(click, complete: true, resolvedLocally: false))
        XCTAssertTrue(reloaded.canRunDirectly(.key(.escape), complete: true, resolvedLocally: true))
        XCTAssertTrue(reloaded.canRunDirectly(.key(.up), complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(.key(.return), complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(.key(.tab), complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(.key(.space), complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(.clickPoint(x: 500, y: 500, target: nil, kind: .single),
                                               complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(.drag(fromX: 100, fromY: 100, toX: 200, toY: 200, target: nil),
                                               complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(.shortcut(.commandSpace), complete: true, resolvedLocally: true))
        XCTAssertTrue(reloaded.canRunDirectly(.openApplication("Safari"), complete: true, resolvedLocally: true))
        XCTAssertTrue(reloaded.canRunDirectly(.typeIn("hello", target: "search field", submit: false), complete: true, resolvedLocally: true))
        XCTAssertFalse(reloaded.canRunDirectly(.typeIn("hello", target: "search field", submit: true), complete: true, resolvedLocally: true))
        reloaded.confirmBeforeRunning = true
        XCTAssertFalse(store.canRunDirectly(click, complete: true, resolvedLocally: true))
    }

    func testModelEditIsBoundToCurrentConnection() throws {
        let endpoint = "https://example.com/v1/chat/completions"
        let current = try Planner(model: "first", api: .chat, endpoint: endpoint)
        let edited = try current.updatingModel("second", api: .chat, endpoint: endpoint)
        XCTAssertEqual(edited.model, "second")
        XCTAssertThrowsError(try edited.updatingModel("third", api: .chat, endpoint: endpoint + "/other"))
        XCTAssertThrowsError(try edited.updatingModel("", api: .chat, endpoint: endpoint))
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
