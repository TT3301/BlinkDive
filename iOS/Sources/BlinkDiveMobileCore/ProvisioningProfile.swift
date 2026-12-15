import Foundation

public enum ProvisioningProfile {
    /// Best-effort display only. The embedded CMS payload is not a trust decision.
    public static func expiration(in data: Data) -> Date? {
        guard let start = data.range(of: Data("<plist".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(
                from: data[start.lowerBound..<end.upperBound], format: nil
              ) as? [String: Any] else { return nil }
        return plist["ExpirationDate"] as? Date
    }

    public static func installedExpiration() -> Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return expiration(in: data)
    }
}
