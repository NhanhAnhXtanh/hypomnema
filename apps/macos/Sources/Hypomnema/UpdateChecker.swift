import Foundation
import HypomnemaKit

/// Says when a newer Mac release exists on GitHub Releases, and nothing else: no download, no install (look
/// `apps/macos/look-app/Support/UpdateChecker.swift`: notify-only, at most once per 12 hours unless asked).
@MainActor
final class UpdateChecker {
    private static let lastCheckKey = "update.lastCheck"
    private static let interval: TimeInterval = 12 * 60 * 60

    private(set) var available: ReleaseCheck.Release?
    var onChange: (() -> Void)?
    private var checking = false

    /// Checks unless one ran in the last 12 hours; force checks now and reports the outcome.
    func check(force: Bool, outcome: ((ReleaseCheck.Outcome) -> Void)? = nil) {
        guard !checking else { return }
        let defaults = UserDefaults.standard
        let last = defaults.double(forKey: Self.lastCheckKey)
        if !force, last > 0, Date().timeIntervalSince1970 - last < Self.interval { return }
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let releasesURL =
            ProcessInfo.processInfo.environment["HYPOMNEMA_RELEASES_URL"].flatMap(URL.init(string:))
            ?? ReleaseCheck.releasesURL
        checking = true
        Task {
            defer { checking = false }
            let result = await ReleaseCheck.check(current: current, firstURL: releasesURL) { url in
                var request = URLRequest(url: url)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.timeoutInterval = 15
                let (data, response) = try await URLSession.shared.data(for: request)
                let http = response as? HTTPURLResponse
                return ReleaseCheck.Page(
                    statusCode: http?.statusCode ?? 0,
                    body: data,
                    linkHeader: http?.value(forHTTPHeaderField: "Link")
                )
            }
            switch result {
            case .updateAvailable(_, let release):
                defaults.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
                available = release
                onChange?()
            case .upToDate:
                defaults.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
                available = nil
                onChange?()
            case .error:
                break
            }
            outcome?(result)
        }
    }
}
