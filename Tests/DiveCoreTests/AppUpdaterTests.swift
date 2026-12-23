import XCTest
@testable import DiveCore

final class AppUpdaterTests: XCTestCase {
    func testUsesReleasesLatestNeverTags() {
        XCTAssertTrue(AppUpdater.latestReleaseAPI.absoluteString.hasSuffix("/repos/byte271/BlinkDive/releases/latest"))
        XCTAssertFalse(AppUpdater.latestReleaseAPI.absoluteString.lowercased().contains("/tags"))
    }

    func testRejectsLegacyPreviewDraftAndPrerelease() {
        let cases = [
            #"{"tag_name":"v1.0.0","draft":false,"prerelease":false,"name":"Preview","assets":[]}"#,
            #"{"tag_name":"v1.0.0","draft":false,"prerelease":false,"name":"BlinkDive RC2","assets":[]}"#,
            #"{"tag_name":"v0.4.2","draft":false,"prerelease":false,"name":"v0.4.2 · First public preview","assets":[]}"#,
            #"{"tag_name":"v0.4.1","draft":false,"prerelease":false,"name":"v0.4.1","assets":[]}"#,
            #"{"tag_name":"v0.4.5","draft":false,"prerelease":false,"name":"Internal preview build","assets":[]}"#,
            #"{"tag_name":"v0.2.2","draft":false,"prerelease":true,"name":"v0.2.2","assets":[]}"#,
            #"{"tag_name":"v0.2.2","draft":true,"prerelease":false,"name":"v0.2.2","assets":[]}"#,
            #"{"tag_name":"v0.2.2-beta.1","draft":false,"prerelease":false,"name":"v0.2.2-beta.1","assets":[]}"#
        ]
        for json in cases {
            XCTAssertNil(AppUpdater.parseLatestReleaseJSON(Data(json.utf8)), "Expected reject for: \(json)")
        }
    }

    func testParsesStableReleaseSelectsMacAssetAndEvaluates() {
        let json = """
        {
          "tag_name": "v0.2.2",
          "draft": false,
          "prerelease": false,
          "name": "BlinkDive v0.2.2",
          "body": "Skydive UX polish",
          "html_url": "https://github.com/byte271/BlinkDive/releases/tag/v0.2.2",
          "published_at": "2026-12-22T12:00:00Z",
          "assets": [
            {"name": "BlinkDive-0.2.2-macOS-arm64.zip", "browser_download_url": "https://github.com/byte271/BlinkDive/releases/download/v0.2.2/BlinkDive-0.2.2-macOS-arm64.zip", "size": 28700000},
            {"name": "SHA256SUMS", "browser_download_url": "https://github.com/byte271/BlinkDive/releases/download/v0.2.2/SHA256SUMS", "size": 363},
            {"name": "evil.zip", "browser_download_url": "https://evil.example/evil.zip", "size": 10}
          ]
        }
        """
        let release = AppUpdater.parseLatestReleaseJSON(Data(json.utf8))
        XCTAssertNotNil(release)
        XCTAssertEqual(release?.tagName, "v0.2.2")
        XCTAssertEqual(release?.platformAsset?.name, "BlinkDive-0.2.2-macOS-arm64.zip")
        XCTAssertEqual(release?.checksumAsset?.name, "SHA256SUMS")

        if let release {
            XCTAssertEqual(AppUpdater.evaluate(latest: release, current: AppSemVer(0, 2, 1)), .updateAvailable(release))
            XCTAssertEqual(AppUpdater.evaluate(latest: release, current: AppSemVer(0, 2, 2)), .upToDate(release))
            XCTAssertEqual(AppUpdater.evaluate(latest: release, current: AppSemVer(0, 2, 1), skippedTag: "v0.2.2"), .skipped(release))
        }
    }

    func testValidatesAllowedHostsAndSha256Sums() {
        XCTAssertTrue(AppUpdater.isAllowedURL(URL(string: "https://github.com/byte271/BlinkDive/releases/download/v0.2.1/a.zip")!))
        XCTAssertTrue(AppUpdater.isAllowedURL(URL(string: "https://objects.githubusercontent.com/abc")!))
        XCTAssertFalse(AppUpdater.isAllowedURL(URL(string: "http://github.com/byte271/BlinkDive/a.zip")!))
        XCTAssertFalse(AppUpdater.isAllowedURL(URL(string: "https://github.com.evil.test/a.zip")!))

        let hash = String(repeating: "a", count: 64)
        let parsed = AppUpdater.parseSha256Sums("\(hash)  BlinkDive-0.2.2-macOS-arm64.zip\n# comment\n")
        XCTAssertEqual(parsed["blinkdive-0.2.2-macos-arm64.zip"], hash)
    }
}
