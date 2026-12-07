import Foundation

/// The notify-only update check: is there a Mac release on GitHub Releases newer than this app? Nothing is
/// downloaded or installed (look `apps/macos/look-app/Support/UpdateChecker.swift:7-12,32`). Mac releases are tagged
/// `mac-v<version>` and never marked latest, since the node installer reads `releases/latest/download`
/// (`internal/controlplane/nodeapi/install.go:22`), so the check reads the list of releases, not `/releases/latest`.
public enum ReleaseCheck {
    public static let tagPrefix = "mac-v"
    public static let releasesURL = URL(string: "https://api.github.com/repos/kl3inIT/hypomnema/releases?per_page=100")!

    public struct Release: Decodable, Equatable, Sendable {
        public let tagName: String
        public let htmlURL: URL
        public let draft: Bool
        public let prerelease: Bool

        public init(tagName: String, htmlURL: URL, draft: Bool = false, prerelease: Bool = false) {
            self.tagName = tagName
            self.htmlURL = htmlURL
            self.draft = draft
            self.prerelease = prerelease
        }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case draft
            case prerelease
        }

        public var version: String { String(tagName.dropFirst(ReleaseCheck.tagPrefix.count)) }
    }

    /// The newest stable `mac-v*` release newer than current, if any.
    public static func newer(than current: String, in releases: [Release]) -> Release? {
        releases
            .filter { $0.tagName.hasPrefix(tagPrefix) && !$0.draft && !$0.prerelease }
            .filter { isVersion($0.version, newerThan: current) }
            .max { isVersion($1.version, newerThan: $0.version) }
    }

    public static func newer(than current: String, json: Data) throws -> Release? {
        try newer(than: current, in: JSONDecoder().decode([Release].self, from: json))
    }

    /// Numeric dotted-version comparison, "1.10.0" > "1.9.0"; missing or non-numeric parts count as 0 (look
    /// `UpdateChecker.swift`, `isVersion(_:newerThan:)`).
    public static func isVersion(_ lhs: String, newerThan rhs: String) -> Bool {
        let a = components(lhs)
        let b = components(rhs)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func components(_ version: String) -> [Int] {
        version.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }
}
