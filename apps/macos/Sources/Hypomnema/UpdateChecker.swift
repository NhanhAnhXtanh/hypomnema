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

    /// Checks unless one ran in the last 12 hours; force checks now and reports the outcome in words.
    func check(force: Bool, outcome: ((String) -> Void)? = nil) {
        guard !checking else { return }
        let defaults = UserDefaults.standard
        let last = defaults.double(forKey: Self.lastCheckKey)
        if !force, last > 0, Date().timeIntervalSince1970 - last < Self.interval { return }
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        checking = true
        Task {
            defer { checking = false }
            var request = URLRequest(url: ReleaseCheck.releasesURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 15
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    outcome?("Couldn't check for updates.")
                    return
                }
                defaults.set(Date().timeIntervalSince1970, forKey: Self.lastCheckKey)
                available = try ReleaseCheck.newer(than: current, json: data)
                onChange?()
                if let available {
                    outcome?("Hypomnema \(available.version) is available. You have \(current).")
                } else {
                    outcome?("Hypomnema \(current) is the latest version.")
                }
            } catch {
                outcome?("Couldn't check for updates: \(error.localizedDescription)")
            }
        }
    }
}
