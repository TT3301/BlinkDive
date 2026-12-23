import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct AppSemVer: Comparable, Equatable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: AppSemVer, rhs: AppSemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    /// Parses strict stable versions only (e.g. "0.2.2" or "v0.2.2").
    /// Rejects prerelease suffixes like -alpha, -beta, -rc, -preview.
    public static func parseStable(_ raw: String) -> AppSemVer? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var nums = [Int]()
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            if part.count > 1 && part.hasPrefix("0") { return nil }
            guard let n = Int(part), n >= 0 else { return nil }
            nums.append(n)
        }
        return AppSemVer(nums[0], nums[1], nums[2])
    }
}

public struct AppReleaseAsset: Equatable, Sendable {
    public let name: String
    public let downloadURL: URL
    public let sizeBytes: Int64

    public init(name: String, downloadURL: URL, sizeBytes: Int64) {
        self.name = name
        self.downloadURL = downloadURL
        self.sizeBytes = sizeBytes
    }
}

public struct AppReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: AppSemVer
    public let name: String
    public let notes: String
    public let htmlURL: URL
    public let publishedAt: Date?
    public let platformAsset: AppReleaseAsset?
    public let checksumAsset: AppReleaseAsset?

    public init(tagName: String, version: AppSemVer, name: String, notes: String, htmlURL: URL, publishedAt: Date?, platformAsset: AppReleaseAsset?, checksumAsset: AppReleaseAsset?) {
        self.tagName = tagName
        self.version = version
        self.name = name
        self.notes = notes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.platformAsset = platformAsset
        self.checksumAsset = checksumAsset
    }
}

public enum AppUpdateStatus: Equatable, Sendable {
    case upToDate(AppReleaseInfo?)
    case updateAvailable(AppReleaseInfo)
    case skipped(AppReleaseInfo)
    case failed(String)
}

/// Checks GitHub Releases strictly via /releases/latest (NEVER /tags!) so legacy
/// internal preview tags/prereleases (such as v0.4.1 / v0.4.2) are never offered.
public enum AppUpdater {
    public static let repository = "byte271/BlinkDive"
    public static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    public static let releasesPageURL = URL(string: "https://github.com/\(repository)/releases/latest")!

    private static let legacyBlockedTags: Set<String> = ["v0.4.1", "0.4.1", "v0.4.2", "0.4.2"]
    private static let allowedHosts: Set<String> = [
        "api.github.com",
        "github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com"
    ]

    public static func currentVersion(bundle: Bundle = .main) -> AppSemVer {
        if let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
           let parsed = AppSemVer.parseStable(short) {
            return parsed
        }
        return AppSemVer(0, 2, 2)
    }

    public static func isAllowedURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return allowedHosts.contains(host)
    }

    public static func isLegacyBlockedTag(_ tag: String) -> Bool {
        legacyBlockedTags.contains(tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public static func parseLatestReleaseJSON(_ data: Data) -> AppReleaseInfo? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if (root["draft"] as? Bool) == true { return nil }
        if (root["prerelease"] as? Bool) == true { return nil }

        guard let rawTag = root["tag_name"] as? String else { return nil }
        let tag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tag.isEmpty, !isLegacyBlockedTag(tag), let version = AppSemVer.parseStable(tag) else { return nil }

        let name = ((root["name"] as? String) ?? tag).trimmingCharacters(in: .whitespacesAndNewlines)
        if name.range(of: #"(?i)(preview|pre[- ]?release|alpha|beta|nightly|release candidate|\brc\d*\b|預覽|预览|預發|预发|測試版|测试版)"#, options: .regularExpression) != nil {
            return nil
        }

        let notes = ((root["body"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let htmlCandidate = (root["html_url"] as? String).flatMap(URL.init(string:))
        let htmlURL = htmlCandidate.flatMap { isAllowedURL($0) ? $0 : nil } ?? releasesPageURL

        var publishedAt: Date?
        if let pubStr = root["published_at"] as? String {
            let fmt = ISO8601DateFormatter()
            publishedAt = fmt.date(from: pubStr)
        }

        var platformAsset: AppReleaseAsset?
        var checksumAsset: AppReleaseAsset?
        if let assets = root["assets"] as? [[String: Any]] {
            for item in assets {
                guard let assetName = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let urlStr = (item["browser_download_url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let url = URL(string: urlStr), isAllowedURL(url) else {
                    continue
                }
                let size = (item["size"] as? NSNumber)?.int64Value ?? 0
                if assetName.lowercased() == "sha256sums" {
                    checksumAsset = AppReleaseAsset(name: assetName, downloadURL: url, sizeBytes: size)
                    continue
                }
                if assetName.lowercased().contains("macos") && assetName.lowercased().hasSuffix(".zip") {
                    if platformAsset == nil || assetName.lowercased().contains("arm64") {
                        platformAsset = AppReleaseAsset(name: assetName, downloadURL: url, sizeBytes: size)
                    }
                }
            }
        }

        return AppReleaseInfo(
            tagName: tag,
            version: version,
            name: name,
            notes: notes,
            htmlURL: htmlURL,
            publishedAt: publishedAt,
            platformAsset: platformAsset,
            checksumAsset: checksumAsset
        )
    }

    public static func evaluate(latest: AppReleaseInfo?, current: AppSemVer, skippedTag: String = "") -> AppUpdateStatus {
        guard let latest else { return .upToDate(nil) }
        guard latest.version > current else { return .upToDate(latest) }
        let skip = skippedTag.trimmingCharacters(in: .whitespacesAndNewlines)
        if !skip.isEmpty && skip.caseInsensitiveCompare(latest.tagName) == .orderedSame {
            return .skipped(latest)
        }
        return .updateAvailable(latest)
    }

    public static func checkLatest(current: AppSemVer = currentVersion(), skippedTag: String = "") async -> AppUpdateStatus {
        var req = URLRequest(url: latestReleaseAPI)
        req.timeoutInterval = 20
        req.setValue("BlinkDive-Updater/\(current.description)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 25
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                return .failed("GitHub returned HTTP \(code).")
            }
            let release = parseLatestReleaseJSON(data)
            return evaluate(latest: release, current: current, skippedTag: skippedTag)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    public static func parseSha256Sums(_ text: String) -> [String: String] {
        var map = [String: String]()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }
            let hash = parts[0].lowercased()
            guard hash.count == 64, hash.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { continue }
            var file = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if file.hasPrefix("*") { file.removeFirst() }
            let base = URL(fileURLWithPath: file).lastPathComponent
            if !base.isEmpty { map[base.lowercased()] = hash }
        }
        return map
    }

    #if canImport(CryptoKit)
    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
    #endif

    public static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "—" }
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024.0) }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }
}
