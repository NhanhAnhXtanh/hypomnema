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

    public struct Page: Sendable {
        public let statusCode: Int
        public let body: Data
        public let linkHeader: String?

        public init(statusCode: Int, body: Data, linkHeader: String? = nil) {
            self.statusCode = statusCode
            self.body = body
            self.linkHeader = linkHeader
        }
    }

    public enum Outcome: Equatable, Sendable {
        case upToDate(current: String)
        case updateAvailable(current: String, release: Release)
        case error(String)

        public var message: String {
            switch self {
            case .upToDate(let current):
                "Hypomnema \(current) is the latest version."
            case .updateAvailable(let current, let release):
                "Hypomnema \(release.version) is available. You have \(current)."
            case .error(let detail):
                detail.isEmpty ? "Couldn't check for updates." : "Couldn't check for updates: \(detail)"
            }
        }
    }

    /// The newest stable `mac-v*` release newer than current, if any.
    public static func newer(than current: String, in releases: [Release]) -> Release? {
        releases
            .filter { $0.tagName.hasPrefix(tagPrefix) && !$0.draft && !$0.prerelease }
            .filter { $0.htmlURL.scheme == "https" || $0.htmlURL.scheme == "http" }
            .filter { isVersion($0.version, newerThan: current) }
            .max { isVersion($1.version, newerThan: $0.version) }
    }

    public static func newer(than current: String, json: Data) throws -> Release? {
        try newer(than: current, in: JSONDecoder().decode([Release].self, from: json))
    }

    /// Checks GitHub Releases starting at `firstURL`, following `Link` `rel="next"` headers across pages.
    public static func check(
        current: String,
        firstURL: URL = releasesURL,
        maxPages: Int = 20,
        fetch: @Sendable (URL) async throws -> Page
    ) async -> Outcome {
        var nextURL: URL? = firstURL
        var pages = 0
        var all: [Release] = []
        do {
            while let url = nextURL, pages < maxPages {
                pages += 1
                let page = try await fetch(url)
                guard page.statusCode == 200 else {
                    return .error("HTTP \(page.statusCode)")
                }
                let releases = try JSONDecoder().decode([Release].self, from: page.body)
                all.append(contentsOf: releases)
                nextURL = nextPageURL(from: page.linkHeader, sameOriginAs: url)
            }
            if let release = newer(than: current, in: all) {
                return .updateAvailable(current: current, release: release)
            }
            return .upToDate(current: current)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    /// The `rel="next"` target from a GitHub Releases `Link` header, kept to the same origin.
    public static func nextPageURL(from linkHeader: String?, sameOriginAs origin: URL) -> URL? {
        guard let linkHeader else { return nil }
        for entry in linkHeader.split(separator: ",") {
            let parts = entry.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let target = parts.first, target.hasPrefix("<"), target.hasSuffix(">") else { continue }
            let isNext = parts.dropFirst().contains { param in
                let lower = param.lowercased()
                return lower == "rel=\"next\"" || lower == "rel=next"
            }
            guard isNext else { continue }
            let raw = String(target.dropFirst().dropLast())
            guard let url = URL(string: raw), ServerAddress.sameOrigin(url, origin) else { return nil }
            return url
        }
        return nil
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
