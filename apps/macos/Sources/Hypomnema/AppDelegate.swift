import AppKit
import HypomnemaKit

/// The app: a menu bar item, the Connection window, and the server's web client in a window. Closing the window
/// keeps the app in the menu bar (OpenClaw `apps/macos/Sources/OpenClaw/MenuBar.swift`,
/// `applicationShouldTerminateAfterLastWindowClosed`; `docs/platforms/mac/menu-bar.md`).
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let keychain = SessionKeychain()
    private let updates = UpdateChecker()
    private var statusItem: NSStatusItem?
    private var updateItem: NSMenuItem?
    private lazy var model = makeModel()
    private var connection: ConnectionWindowController?
    private var main: WebWindowController?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }

    private var savedServer: URL? { model.current }

    func applicationDidFinishLaunching(_: Notification) {
        NSApp.mainMenu = MainMenu.make(target: self)
        installStatusItem()
        updates.onChange = { [weak self] in self?.showAvailableUpdate() }
        updates.check(force: false)
        NSApp.activate(ignoringOtherApps: true)

        openCurrent()
    }

    /// Opens the current server's web client when its kept session is still taken, else the Connection window.
    private func openCurrent() {
        guard let server = savedServer, let session = model.currentSession else {
            showConnection()
            return
        }
        Task {
            if await SessionClient(origin: server).isValid(session) {
                showMain(session)
            } else {
                showConnection()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        openApp(nil)
        return false
    }

    // MARK: Actions

    @objc func openApp(_: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        if let main {
            main.showWindow(nil)
        } else {
            showConnection()
        }
    }

    /// The GitHub App's page in the signed-in window, where `docs/github-app.md` registers and installs it.
    @objc func openGitHubApp(_: Any?) {
        guard let main, let server = savedServer else {
            showConnection()
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        main.showWindow(nil)
        main.open(NavigationPolicy.gitHubAppSetup(on: server))
    }

    @objc func openConnection(_: Any?) {
        showConnection()
    }

    @objc func openAbout(_: Any?) {
        showConnection(.about)
    }

    @objc func checkForUpdates(_: Any?) {
        updates.check(force: true) { outcome in
            let alert = NSAlert()
            alert.messageText = outcome.message
            if case .updateAvailable(_, let release) = outcome {
                alert.addButton(withTitle: "Open Release Page")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(release.htmlURL)
                }
            } else {
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }
    }

    @objc func openRelease(_: Any?) {
        if let release = updates.available { NSWorkspace.shared.open(release.htmlURL) }
    }

    @objc func reload(_: Any?) {
        main?.webView.reload()
    }

    // MARK: Windows

    private func showConnection(_ pane: ConnectionWindowController.Pane = .connection) {
        let controller = connection ?? ConnectionWindowController(model: model)
        connection = controller
        if pane == .connection { model.showCurrent() }
        controller.select(pane)
        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private func makeModel() -> ConnectionModel {
        let model = ConnectionModel(keychain: keychain)
        model.onSignedIn = { [weak self] session in self?.signedIn(session) }
        model.onSignOut = { [weak self] server in self?.signOut(server) }
        model.onSwitch = { [weak self] _ in
            self?.closeMain()
            self?.openCurrent()
        }
        model.onRemove = { [weak self] server in self?.signOut(server) }
        return model
    }

    private func signedIn(_ session: StoredSession) {
        do {
            try keychain.save(session)
        } catch {
            NSAlert(error: error).runModal()
        }
        connection?.close()
        showMain(session)
    }

    /// Forgets a server's session here and on the server, and closes its window when it is open.
    private func signOut(_ server: URL) {
        let session = keychain.load(origin: server)
        keychain.delete(origin: server)
        if let main, ServerAddress.sameOrigin(main.server, server) { closeMain() }
        Task {
            if let session { await SessionClient(origin: server).signOut(session) }
            await WebWindowController.forget(server: server)
        }
    }

    private func closeMain() {
        main?.close()
        main = nil
    }

    private func showMain(_ session: StoredSession) {
        main?.close()
        let controller = WebWindowController(session: session)
        main = controller
        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
    }

    // MARK: Menu bar item

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "brain", accessibilityDescription: "Hypomnema")
            button.setAccessibilityIdentifier("hypomnema-status-item")
            button.toolTip = "Hypomnema"
        }
        let menu = NSMenu()
        let update = NSMenuItem(title: "", action: #selector(openRelease(_:)), keyEquivalent: "")
        update.target = self
        update.identifier = NSUserInterfaceItemIdentifier("status-update")
        update.isHidden = true
        menu.addItem(update)
        // Identifiers tell these apart from the main menu's own Quit in UI tests.
        let open = menu.addItem(withTitle: "Open Hypomnema", action: #selector(openApp(_:)), keyEquivalent: "")
        open.target = self
        open.identifier = NSUserInterfaceItemIdentifier("status-open")
        let connection = menu.addItem(
            withTitle: "Connection…", action: #selector(openConnection(_:)), keyEquivalent: "")
        connection.target = self
        connection.identifier = NSUserInterfaceItemIdentifier("status-connection")
        let gitHubApp = menu.addItem(
            withTitle: "GitHub App…", action: #selector(openGitHubApp(_:)), keyEquivalent: "")
        gitHubApp.target = self
        gitHubApp.identifier = NSUserInterfaceItemIdentifier("status-github-app")
        menu.addItem(.separator())
        let quit = menu.addItem(
            withTitle: "Quit Hypomnema", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
        quit.identifier = NSUserInterfaceItemIdentifier("status-quit")
        item.menu = menu
        statusItem = item
        updateItem = update
    }

    private func showAvailableUpdate() {
        guard let release = updates.available else {
            updateItem?.isHidden = true
            return
        }
        updateItem?.title = "Hypomnema \(release.version) is available…"
        updateItem?.isHidden = false
    }
}
